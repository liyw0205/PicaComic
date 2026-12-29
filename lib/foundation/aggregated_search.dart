import 'dart:async';
import 'dart:collection';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../comic_source/comic_source.dart';
import '../network/base_comic.dart';
import '../network/cloudflare.dart';
import '../network/nhentai_network/tag_stack.dart';
import '../network/res.dart';
import '../network/search_language.dart';

/// One source's immutable input and pagination session for a search.
class AggregatedSearchQuery {
  AggregatedSearchQuery({
    required this.sourceKey,
    required this.sourceName,
    required this.keyword,
    required SearchFunction loadPage,
    List<String> options = const [],
  })  : options = List.unmodifiable(options),
        _loadPage = loadPage;

  factory AggregatedSearchQuery.forSource(ComicSource source,
      {required String keyword, int languageIndex = 0, List<String>? options}) {
    final data = source.searchPageData;
    if (data?.loadPage == null) {
      throw ArgumentError.value(source.key, 'source', 'No paged search');
    }
    final defaults = data!.searchOptions;
    final values = options != null &&
            (defaults == null || options.length == defaults.length)
        ? options
        : [
            for (final option in defaults ?? <SearchOptions>[])
              option.defaultValue
          ];
    return AggregatedSearchQuery(
      sourceKey: source.key,
      sourceName: source.name,
      keyword: source.key == 'nhentai'
          ? withNhentaiSearchLanguage(keyword, languageIndex)
          : withDefaultSearchLanguage(keyword, languageIndex,
              enabled: data.enableLanguageFilter),
      options: values,
      loadPage: data.createSession?.call(languageIndex) ?? data.loadPage!,
    );
  }

  final String sourceKey;
  final String sourceName;
  final String keyword;
  final List<String> options;
  final SearchFunction _loadPage;
}

class AggregatedSearchSource {
  AggregatedSearchSource._(this.query);

  final AggregatedSearchQuery query;
  final _comics = <BaseComic>[];
  final _ids = <String>{};
  int _page = 0;
  int? _totalPages;
  int _emptyPages = 0;
  String? _error;
  DateTime? _errorAt;
  Uri? _challenge;
  int _cfAutoRetries = 0;
  bool _forceRunning = false;
  bool _loading = false;
  Completer<void>? _pending;

  List<BaseComic> get comics => UnmodifiableListView(_comics);
  int get page => _page;
  int? get totalPages => _totalPages;
  String? get error => _error;
  bool get loading => _loading || _forceRunning;
  bool get queued => _pending != null && !_loading;
  bool get hasMore => _totalPages == null || _page < _totalPages!;

  /// Unknown pagination can contain filtered empty pages. Keep manual paging
  /// available, while limiting automatic scans of repeated empty responses.
  bool get canAutoLoad => hasMore && (_totalPages != null || _emptyPages < 4);
}

/// Owns one query across both result views. Old requests retain their physical
/// slots until completion, even after the user changes the keyword or stops.
class AggregatedSearchController extends ChangeNotifier {
  AggregatedSearchController(
      {this.maxConcurrentRequests = 3,
      CloudflareChallengeCenter? challengeCenter})
      : _center = challengeCenter ?? CloudflareChallengeCenter.instance {
    if (maxConcurrentRequests < 1) {
      throw ArgumentError.value(maxConcurrentRequests, 'maxConcurrentRequests');
    }
    _center.addListener(_onCenterChanged);
  }

  final int maxConcurrentRequests;
  final CloudflareChallengeCenter _center;
  final _queue = Queue<AggregatedSearchSource>();
  final _sources = <String, AggregatedSearchSource>{};
  int _active = 0;
  bool _stopped = false;
  bool _disposed = false;

  List<AggregatedSearchSource> get sources =>
      List.unmodifiable(_sources.values);
  bool get stopped => _stopped;
  bool get busy => _sources.values.any((s) => s.loading || s.queued);

  void search(Iterable<AggregatedSearchQuery> queries) {
    if (_disposed) return;
    final next = <String, AggregatedSearchSource>{};
    for (final query in queries) {
      if (next.containsKey(query.sourceKey)) {
        throw ArgumentError.value(
            query.sourceKey, 'queries', 'Duplicate source');
      }
      next[query.sourceKey] = AggregatedSearchSource._(query);
    }
    _releaseQueue();
    _sources
      ..clear()
      ..addAll(next);
    _stopped = false;
    for (final source in _sources.values) {
      _enqueue(source);
    }
    _drain();
    notifyListeners();
  }

  void stop() {
    if (_disposed || _stopped) return;
    _stopped = true;
    notifyListeners();
  }

  void resume() {
    if (_disposed || !_stopped) return;
    _stopped = false;
    _drain();
    notifyListeners();
  }

  Future<void> loadMore(String sourceKey) {
    final source = _sources[sourceKey];
    if (_disposed || _stopped || source == null || source.error != null) {
      return Future.value();
    }
    final pending = _enqueue(source);
    _drain();
    notifyListeners();
    return pending;
  }

  Future<void> retry(String sourceKey) {
    final source = _sources[sourceKey];
    if (_disposed || _stopped || source == null || source.error == null) {
      return Future.value();
    }
    return _retrySource(source, force: false);
  }

  /// Retries a single source even when the rest of the queue was stopped
  /// (e.g. right after completing a Cloudflare verification).
  Future<void> retryAfterVerification(String sourceKey) {
    final source = _sources[sourceKey];
    if (_disposed || source == null || source.error == null) {
      return Future.value();
    }
    source._cfAutoRetries = 0;
    return _retrySource(source, force: true);
  }

  Future<void> _retrySource(AggregatedSearchSource source,
      {required bool force}) {
    if (_disposed || !_current(source)) return Future.value();
    if (!force && (_stopped || source.error == null)) return Future.value();
    _releaseRetry(source);
    source._error = null;
    source._errorAt = null;
    if (source._loading || source._forceRunning) return Future.value();
    if (!force && _stopped) return Future.value();
    source._pending = Completer<void>();
    if (force) {
      source._forceRunning = true;
      _active++;
      unawaited(_load(source));
      return source._pending!.future;
    }
    _queue.add(source);
    _drain();
    notifyListeners();
    return source._pending!.future;
  }

  Future<void> _enqueue(AggregatedSearchSource source) {
    if (source._pending != null) return source._pending!.future;
    if (!source.hasMore) return Future.value();
    source._pending = Completer<void>();
    _queue.add(source);
    return source._pending!.future;
  }

  void _drain() {
    while (!_disposed &&
        !_stopped &&
        _active < maxConcurrentRequests &&
        _queue.isNotEmpty) {
      final source = _queue.removeFirst();
      source._loading = true;
      _active++;
      unawaited(_load(source));
    }
  }

  bool _current(AggregatedSearchSource source) =>
      !_disposed && identical(_sources[source.query.sourceKey], source);

  void _releaseRetry(AggregatedSearchSource source) {
    final uri = source._challenge;
    if (uri == null) return;
    _center.releaseRetry(uri, source);
    source._challenge = null;
  }

  void _onCenterChanged() {
    if (_disposed) return;
    final pendingOrigins = {for (final c in _center.pending) c.key};
    for (final source in _sources.values) {
      final challengeUri = source._challenge;
      if (challengeUri == null ||
          source._loading ||
          source._forceRunning ||
          source._pending != null ||
          source.error == null) {
        continue;
      }
      final canonical = canonicalCloudflareChallengeUri(challengeUri).origin;
      if (pendingOrigins.contains(canonical)) continue;
      // Challenge disappeared from pending (completed). Guard against loops:
      // only auto-retry once per error cycle, unless a new challenge is queued.
      if (source._cfAutoRetries >= 2) continue;
      source._cfAutoRetries++;
      unawaited(_retrySource(source, force: true));
    }
  }

  void _recordError(AggregatedSearchSource source, String message) {
    source._error = message;
    source._errorAt = DateTime.now();
    final challenge = CloudflareException.fromString(message);
    if (challenge == null) return;
    final uri = Uri.tryParse(challenge.url);
    if (uri == null ||
        uri.host.isEmpty ||
        !{'http', 'https'}.contains(uri.scheme)) return;
    _center.enqueue(challenge, pageErrorSince: source._errorAt);
    if (!_current(source)) return;
    source._challenge = uri;
    source._cfAutoRetries = 0;
    _center.bindRetry(uri, source, () async {
      if (!_current(source) || source._challenge != uri) return;
      await _retrySource(source, force: true);
    });
  }

  String _describeError(Object error) {
    if (error is TimeoutException) return '请求超时';
    if (error is DioException) {
      if (error.type == DioExceptionType.connectionTimeout ||
          error.type == DioExceptionType.receiveTimeout ||
          error.type == DioExceptionType.sendTimeout) {
        return '请求超时';
      }
      final status = error.response?.statusCode;
      if (status != null) return 'HTTP $status 请求失败';
      final message = error.message?.trim();
      if (message != null && message.isNotEmpty) {
        return message.length > 160 ? message.substring(0, 160) : message;
      }
      return '网络请求失败 (${error.type.name})';
    }
    final text = error.toString().trim();
    if (text.isEmpty) return '加载失败 (${error.runtimeType})';
    final cleaned = text.replaceFirst(RegExp(r'^\w*Exception:\s*'), '');
    return cleaned.length > 200 ? cleaned.substring(0, 200) : cleaned;
  }

  Future<void> _load(AggregatedSearchSource source) async {
    try {
      final query = source.query;
      final next = source._page + 1;
      final response = await Future<Res<List<BaseComic>>>.sync(
          () => query._loadPage(query.keyword, next, List.of(query.options)));
      if (!_current(source)) return;
      if (response.error) {
        _recordError(source, response.errorMessageWithoutNull);
        return;
      }
      final added = response.data
          .where((comic) => source._ids.add(comic.id))
          .toList(growable: false);
      source._comics.addAll(added);
      source._emptyPages = added.isEmpty ? source._emptyPages + 1 : 0;
      source._page = next;
      if (response.subData is int && response.subData >= 0) {
        source._totalPages = response.subData as int;
      }
    } catch (error) {
      if (_current(source)) {
        if (error is CloudflareException) {
          _recordError(source, error.toString());
        } else {
          source._error = _describeError(error);
          source._errorAt = DateTime.now();
        }
      }
    } finally {
      _active--;
      source._loading = false;
      source._forceRunning = false;
      source._pending?.complete();
      source._pending = null;
      if (!_stopped) _drain();
      if (!_disposed) notifyListeners();
    }
  }

  void _releaseQueue() {
    for (final source in _sources.values) {
      _releaseRetry(source);
    }
    while (_queue.isNotEmpty) {
      final source = _queue.removeFirst();
      source._pending?.complete();
      source._pending = null;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _center.removeListener(_onCenterChanged);
    _releaseQueue();
    _sources.clear();
    super.dispose();
  }
}
