import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:sqlite3/sqlite3.dart';

import 'translation_preparation.dart';

typedef ProcessTranslationPage = Future<void> Function(
    int page, void Function() beforeSend);
typedef PrepareTranslation = Future<ProcessTranslationPage> Function(
    ChapterTask task);

enum ChapterState { queued, running, paused, finished, cancelled }

class ChapterTask {
  ChapterTask(Row row)
      : id = row['id'],
        title = row['title'],
        total = row['total'],
        done = row['done'],
        failed = row['failed'],
        uncertain = row['uncertain'],
        state = ChapterState.values.byName(row['state']),
        context = jsonDecode(row['context']),
        reason = row['reason'];
  final String id, title, reason;
  final int total, done, failed, uncertain;
  final ChapterState state;
  final Map<String, dynamic> context;
}

/// Only the network boundary is ambiguous after process death. Pending image
/// loads can be repeated, while outstanding provider requests need an explicit retry.
class ChapterTasks extends ChangeNotifier {
  ChapterTasks(String path, this.prepare, {this.priorityPages})
      : _db = sqlite3.open(path) {
    _db.execute('''CREATE TABLE IF NOT EXISTS chapters (
      id TEXT PRIMARY KEY, title TEXT NOT NULL, context TEXT NOT NULL, total INTEGER NOT NULL,
      state TEXT NOT NULL, reason TEXT NOT NULL DEFAULT '')''');
    _db.execute('''CREATE TABLE IF NOT EXISTS work (
      chapter TEXT NOT NULL, page INTEGER NOT NULL, state TEXT NOT NULL,
      PRIMARY KEY(chapter, page))''');
    _db.execute("UPDATE work SET state='uncertain' WHERE state='sending'");
    _db.execute("UPDATE chapters SET state='queued' WHERE state='running'");
    _db.execute(
        'CREATE TABLE IF NOT EXISTS enabled_books (id TEXT PRIMARY KEY)');
  }

  final Database _db;
  final PrepareTranslation prepare;
  final Iterable<int> Function(ChapterTask task)? priorityPages;
  bool enabled(String source, String book) =>
      _db.select('SELECT 1 FROM enabled_books WHERE id=?', [
        jsonEncode([source, book])
      ]).isNotEmpty;
  void setEnabled(String source, String book, bool value) {
    _db.execute(
        value
            ? 'INSERT OR IGNORE INTO enabled_books VALUES (?)'
            : 'DELETE FROM enabled_books WHERE id=?',
        [
          jsonEncode([source, book])
        ]);
  }

  Future<void>? _active;
  final _pageScopes = <String, TranslationScope>{};
  Future<void> get idle => _active ?? Future.value();

  List<ChapterTask> list() => _db.select('''SELECT c.*,
    COUNT(CASE WHEN w.state='done' THEN 1 END) AS done,
    COUNT(CASE WHEN w.state='failed' THEN 1 END) AS failed,
    COUNT(CASE WHEN w.state='uncertain' THEN 1 END) AS uncertain
    FROM chapters c LEFT JOIN work w ON c.id=w.chapter
    GROUP BY c.id ORDER BY c.rowid DESC''').map(ChapterTask.new).toList();

  bool contains(String id) =>
      _db.select('SELECT 1 FROM chapters WHERE id=?', [id]).isNotEmpty;

  void enqueue(
      String id, String title, Map<String, dynamic> context, int count) {
    if (count <= 0 || contains(id)) return;
    _db.execute('BEGIN');
    try {
      _db.execute(
          "INSERT INTO chapters(id,title,context,total,state) VALUES (?,?,?,?,'queued')",
          [id, title, jsonEncode(context), count]);
      final insert = _db.prepare("INSERT INTO work VALUES (?,?,'pending')");
      try {
        for (var i = 0; i < count; i++) {
          insert.execute([id, i]);
        }
      } finally {
        insert.dispose();
      }
      _db.execute('COMMIT');
    } catch (_) {
      _db.execute('ROLLBACK');
      rethrow;
    }
    start();
  }

  void start() {
    _active ??= Future<void>.microtask(_drain).whenComplete(() {
      _active = null;
    });
    notifyListeners();
  }

  void pause(String id) => _set(id, ChapterState.paused);
  void cancel(String id) => _set(id, ChapterState.cancelled);
  Future<void> pauseForRestore() async {
    for (final task in list()) {
      if (task.state == ChapterState.queued ||
          task.state == ChapterState.running) {
        pause(task.id);
      }
    }
    await idle;
  }

  List<int> failedPages(String id) => _db
      .select(
          "SELECT page FROM work WHERE chapter=? AND state IN ('failed','uncertain') ORDER BY page",
          [id])
      .map((row) => row['page'] as int)
      .toList();

  void retryPage(String id, int page) {
    if (_state(id) == ChapterState.running) return;
    _db.execute(
        "UPDATE work SET state='pending' WHERE chapter=? AND page=? AND state IN ('failed','uncertain')",
        [id, page]);
    if (_db.getUpdatedRows() == 1) resume(id);
  }

  void resume(String id, {bool retryFailures = false}) {
    if (_state(id) == ChapterState.running) return;
    if (retryFailures) {
      _db.execute(
          "UPDATE work SET state='pending' WHERE chapter=? AND state IN ('failed','uncertain')",
          [id]);
    }
    _set(id, ChapterState.queued);
    start();
  }

  ChapterState _state(String id) => ChapterState.values.byName(
      _db.select('SELECT state FROM chapters WHERE id=?', [id]).first['state']);
  void _set(String id, ChapterState state, [String reason = '']) {
    _db.execute('UPDATE chapters SET state=?,reason=? WHERE id=?',
        [state.name, reason, id]);
    if (state == ChapterState.paused || state == ChapterState.cancelled) {
      _pageScopes[id]?.cancel();
    }
    notifyListeners();
  }

  int? _priorityPage(ChapterTask task) {
    for (final page in priorityPages?.call(task) ?? <int>[]) {
      if (_db.select(
          "SELECT 1 FROM work WHERE chapter=? AND page=? AND state='pending'",
          [task.id, page]).isNotEmpty) return page;
    }
    return null;
  }

  Future<void> _drain() async {
    var priorityStreak = 0;
    String? yielded;
    while (true) {
      var waiting =
          list().where((j) => j.state == ChapterState.queued).toList();
      if (yielded != null && waiting.length > 1) {
        waiting.removeWhere((j) => j.id == yielded);
      }
      yielded = null;
      final priority = priorityStreak < 3
          ? waiting.where((j) => _priorityPage(j) != null).lastOrNull
          : null;
      final queued = priority ?? waiting.lastOrNull;
      if (queued == null) return;
      final id = queued.id;
      _set(id, ChapterState.running);
      ProcessTranslationPage process;
      try {
        process = await prepare(queued);
      } catch (_) {
        if (_state(id) == ChapterState.running) {
          _set(id, ChapterState.paused, '章节或翻译配置暂不可用');
        }
        continue;
      }
      var failures = 0;
      while (_state(id) == ChapterState.running) {
        final next = _db.select(
            "SELECT page FROM work WHERE chapter=? AND state='pending' ORDER BY page LIMIT 1",
            [id]);
        if (next.isEmpty) {
          final remaining = _db.select(
              "SELECT 1 FROM work WHERE chapter=? AND state!='done' LIMIT 1",
              [id]);
          _set(
              id,
              remaining.isEmpty ? ChapterState.finished : ChapterState.paused,
              remaining.isEmpty ? '' : '部分页面需要手动重试');
          break;
        }
        var page = next.first['page'] as int;
        final candidate = priorityStreak < 3 ? _priorityPage(queued) : null;
        if (candidate != null) page = candidate;
        priorityStreak = candidate != null ? priorityStreak + 1 : 0;
        void mark(String state) => _db.execute(
            'UPDATE work SET state=? WHERE chapter=? AND page=?',
            [state, id, page]);
        final scope = TranslationScope();
        _pageScopes[id] = scope;
        var sent = false;
        try {
          await scope.run(() => process(page, () {
                if (_state(id) != ChapterState.running)
                  throw const _TaskStopped();
                mark('sending');
                sent = true;
              }));
          mark('done');
          failures = 0;
        } on TranslationCancelledException {
          break;
        } on TranslationBusyError {
          mark(sent ? 'failed' : 'pending');
          if (_state(id) == ChapterState.running) {
            _set(id, ChapterState.paused,
                sent ? '翻译请求失败，请手动重试' : '翻译图片队列繁忙，继续后处理');
          }
          break;
        } on _TaskStopped {
          break;
        } catch (_) {
          mark('failed');
          if (++failures >= 3 && _state(id) == ChapterState.running) {
            _set(id, ChapterState.paused, '连续三页失败，已暂停');
          }
        } finally {
          if (identical(_pageScopes[id], scope)) _pageScopes.remove(id);
        }
        notifyListeners();
        final others = list().where((j) => j.state == ChapterState.queued);
        if (_state(id) == ChapterState.running &&
            others.isNotEmpty &&
            (priorityStreak >= 3 ||
                (_priorityPage(queued) == null &&
                    others.any((j) => _priorityPage(j) != null))) &&
            _db.select(
                "SELECT 1 FROM work WHERE chapter=? AND state='pending' LIMIT 1",
                [id]).isNotEmpty) {
          // Yield only after a page has safely finished, never during a request.
          _set(id, ChapterState.queued);
          yielded = id;
          break;
        }
      }
    }
  }

  Future<void> clear() async {
    _db.execute(
        "UPDATE chapters SET state='cancelled' WHERE state IN ('running','queued')");
    for (final scope in _pageScopes.values.toList()) {
      scope.cancel();
    }
    await idle;
    _db.execute('DELETE FROM work');
    _db.execute('DELETE FROM chapters');
    _db.execute('DELETE FROM enabled_books');
    notifyListeners();
  }

  @override
  void dispose() {
    assert(_active == null);
    _db.dispose();
    super.dispose();
  }
}

class _TaskStopped implements Exception {
  const _TaskStopped();
}
