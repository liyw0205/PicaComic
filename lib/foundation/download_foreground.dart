import 'dart:convert';

class DownloadForegroundProgress {
  DownloadForegroundProgress({
    required this.completed,
    required this.total,
    required this.title,
    required this.content,
  }) {
    _counter(completed, max: 0x7fffffff);
    _counter(total, max: 0x7fffffff);
    if (total > 0 && completed > total) {
      throw const FormatException('Invalid download foreground progress');
    }
    _text(title, 256, nonEmpty: true);
    _text(content, 1024);
  }

  final int completed;
  final int total;
  final String title;
  final String content;

  factory DownloadForegroundProgress.fromMap(Map<dynamic, dynamic> value) {
    _keys(value, const {'completed', 'total', 'title', 'content'});
    return DownloadForegroundProgress(
      completed: _counter(value['completed'], max: 0x7fffffff),
      total: _counter(value['total'], max: 0x7fffffff),
      title: _text(value['title'], 256, nonEmpty: true),
      content: _text(value['content'], 1024),
    );
  }

  Map<String, dynamic> toMap() => {
        'completed': completed,
        'total': total,
        'title': title,
        'content': content,
      };

  @override
  bool operator ==(Object other) =>
      other is DownloadForegroundProgress &&
      completed == other.completed &&
      total == other.total &&
      title == other.title &&
      content == other.content;

  @override
  int get hashCode => Object.hash(completed, total, title, content);
}

class DownloadForegroundStamp {
  DownloadForegroundStamp({
    required this.session,
    required this.revision,
    required this.run,
  }) {
    _session(session);
    _counter(revision, positive: true);
    _counter(run);
  }

  final String session;
  final int revision;
  final int run;

  Map<String, dynamic> toMap() => {
        'session': session,
        'revision': revision,
        'run': run,
      };
}

enum DownloadForegroundEventReason { timeout, stopped }

class DownloadForegroundEvent {
  DownloadForegroundEvent({
    required this.session,
    required this.run,
    required this.reason,
  }) {
    _session(session);
    _counter(run, positive: true);
  }

  final String session;
  final int run;
  final DownloadForegroundEventReason reason;

  factory DownloadForegroundEvent.fromMap(Map<dynamic, dynamic> value) {
    _keys(value, const {'session', 'run', 'reason'});
    final reason = switch (value['reason']) {
      'timeout' => DownloadForegroundEventReason.timeout,
      'stopped' => DownloadForegroundEventReason.stopped,
      _ => throw const FormatException('Invalid download foreground event'),
    };
    return DownloadForegroundEvent(
      session: _session(value['session']),
      run: _counter(value['run'], positive: true),
      reason: reason,
    );
  }
}

// A successful stop must also reject delayed starts from older revisions.
// A successful start means startForeground completed, not merely requested.
abstract class DownloadForegroundPort {
  bool get supported;
  Future<String?> open();
  Future<bool> start(
      DownloadForegroundStamp stamp, DownloadForegroundProgress progress);
  Future<bool> update(
      DownloadForegroundStamp stamp, DownloadForegroundProgress progress);
  Future<bool> stop(DownloadForegroundStamp stamp);
  void listenForEvents(void Function(DownloadForegroundEvent) onEvent);
  void stopListeningForEvents();
}

void _keys(Map<dynamic, dynamic> value, Set<String> expected) {
  if (value.length != expected.length ||
      value.keys.any((key) => !expected.contains(key))) {
    throw const FormatException('Invalid download foreground fields');
  }
}

int _counter(dynamic value,
    {int max = 0x1fffffffffffff, bool positive = false}) {
  if (value is! int || value < (positive ? 1 : 0) || value > max) {
    throw const FormatException('Invalid download foreground counter');
  }
  return value;
}

String _session(dynamic value) {
  if (value is! String ||
      !RegExp(r'^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$')
          .hasMatch(value)) {
    throw const FormatException('Invalid download foreground session');
  }
  return value;
}

String _text(dynamic value, int maxBytes, {bool nonEmpty = false}) {
  if (value is! String ||
      value.length > maxBytes ||
      utf8.encode(value).length > maxBytes ||
      value.runes.any((rune) => rune < 32 || rune == 127) ||
      (nonEmpty && value.trim().isEmpty)) {
    throw const FormatException('Invalid download foreground text');
  }
  return value;
}
