import 'dart:io';

/// Private-to-the-relay, bounded, session-only byte storage. No URLs or cookies
/// are written to disk. Each transfer has its own file, so concurrent seeks
/// cannot overwrite bytes another player request is reading.
class StreamRangeCache {
  StreamRangeCache(this.directory, this.maxBytes);

  final Directory directory;
  final int maxBytes;
  final _entries = <_Entry>[];
  int _bytes = 0;
  int _files = 0;
  int _generation = 0;
  bool _closed = false;
  _Media? _media;

  CachedStreamRange? lookup(String? range, String? ifRange) {
    return _lookup(range, ifRange, allowPrefix: false);
  }

  /// Only stitch a prefix when a strong ETag can prove that the missing tail
  /// belongs to the same representation. Unknown/weak validators fall back.
  CachedStreamRange? prefix(String? range, String? ifRange) {
    final etag = _media?.headers[HttpHeaders.etagHeader];
    if (etag == null || !etag.startsWith('"') || !etag.endsWith('"')) {
      return null;
    }
    return _lookup(range, ifRange, allowPrefix: true);
  }

  CachedStreamRange? _lookup(String? range, String? ifRange,
      {required bool allowPrefix}) {
    final media = _media;
    if (_closed || media == null || !media.matchesIfRange(ifRange)) return null;
    final bounds = media.bounds(range);
    if (bounds == null) return null;
    final parts = <_Part>[];
    var offset = bounds.$1;
    while (offset <= bounds.$2) {
      _Entry? best;
      for (final entry in _entries) {
        if (entry.start <= offset &&
            entry.end >= offset &&
            (best == null || entry.end > best.end)) {
          best = entry;
        }
      }
      if (best == null) {
        if (!allowPrefix || parts.isEmpty) return null;
        break;
      }
      if (parts.isNotEmpty && !_hasStrongETag) {
        // Without an entity validator only reuse bytes from one transfer;
        // identical lengths alone do not prove two responses can be joined.
        return null;
      }
      final end = best.end < bounds.$2 ? best.end : bounds.$2;
      parts.add(_Part(best.file, offset - best.start, end - offset + 1));
      offset = end + 1;
    }
    return CachedStreamRange._(
        media, bounds.$1, bounds.$2, offset - 1, range != null, parts);
  }

  Future<StreamRangeWriter?> begin(HttpClientResponse response) async {
    if (_closed) return null;
    final media = _Media.fromResponse(response);
    if (media == null) return null;
    final previous = _media;
    if (previous != null && !previous.sameEntity(media)) {
      // Retain retired files until close: an already-running cache reader may
      // still hold one. Their bytes still count against the session limit.
      _entries.clear();
      _generation++;
    }
    _media = media;
    // Even when full, invalidate old bytes on a new entity before falling back
    // to passthrough; otherwise later seeks could serve the retired video.
    if (maxBytes == 0 || _files >= 128 || _bytes >= maxBytes) return null;
    final number = _files++;
    final generation = _generation;
    try {
      final file = File('${directory.path}/$number');
      final handle = await file.open(mode: FileMode.write);
      return StreamRangeWriter._(
          this, generation, media.start, media.responseLength, file, handle);
    } on FileSystemException {
      return null; // Disk failures must not break playback.
    }
  }

  bool get _hasStrongETag {
    final etag = _media?.headers[HttpHeaders.etagHeader];
    return etag != null && etag.startsWith('"') && etag.endsWith('"');
  }

  Future<void> close() async {
    _closed = true;
    _entries.clear();
    if (await directory.exists()) await directory.delete(recursive: true);
  }
}

class StreamRangeWriter {
  StreamRangeWriter._(this._cache, this._generation, this._start,
      this._expected, this._file, this._handle);

  final StreamRangeCache _cache;
  final int _generation;
  final int _start;
  final int _expected;
  final File _file;
  final RandomAccessFile _handle;
  int _received = 0;
  int _stored = 0;
  _Entry? _entry;
  bool _stopped = false;
  bool _invalid = false;

  Future<void> add(List<int> chunk) async {
    _received += chunk.length;
    if (_received > _expected) _invalid = true;
    if (_stopped ||
        _invalid ||
        _cache._closed ||
        _generation != _cache._generation) {
      return;
    }
    final remaining = _cache.maxBytes - _cache._bytes;
    // All bytes in this chunk have already arrived. A capacity-limited prefix
    // of it is just as valid; never label bytes not written as a cache hit.
    final length = chunk.length < remaining ? chunk.length : remaining;
    if (length == 0) {
      _stopped = true;
      return;
    }
    if (length < chunk.length) _stopped = true;
    _cache._bytes += length; // Reserve before yielding to other writers.
    try {
      await _handle.writeFrom(chunk, 0, length);
      _stored += length;
      if (!_cache._closed && _generation == _cache._generation) {
        final entry = _entry ??= _Entry(_file, _start, 0);
        if (entry.length == 0) _cache._entries.add(entry);
        // A seek can arrive before the old socket reports its disconnect.
        // Publish only bytes whose write has completed, never expected length.
        entry.length = _stored;
      }
    } on FileSystemException {
      _invalid = true;
    }
  }

  Future<void> finish() async {
    try {
      await _handle.close();
    } on FileSystemException {
      _invalid = true;
    }
    // A socket cancellation/timeout/truncated response never expands coverage:
    // its complete written chunks remain a prefix, not the advertised length.
    if (_invalid) _cache._entries.remove(_entry);
  }
}

class CachedStreamRange {
  CachedStreamRange._(this._media, this.start, this.end, this.cachedEnd,
      this.partial, this._parts);

  final _Media _media;
  final int start;
  final int end;
  final int cachedEnd;
  final bool partial;
  final List<_Part> _parts;

  String get missingRange => 'bytes=${cachedEnd + 1}-$end';
  String get validator => _media.headers[HttpHeaders.etagHeader]!;

  bool acceptsTail(HttpClientResponse response) {
    final media = _Media.fromResponse(response);
    return response.statusCode == HttpStatus.partialContent &&
        media != null &&
        media.start == cachedEnd + 1 &&
        media.responseLength == end - cachedEnd &&
        _media.sameEntity(media);
  }

  void setHeaders(HttpResponse response) {
    response.statusCode = partial ? HttpStatus.partialContent : HttpStatus.ok;
    _media.headers.forEach(response.headers.set);
    response.contentLength = end - start + 1;
    response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
    if (partial) {
      response.headers.set(
          HttpHeaders.contentRangeHeader, 'bytes $start-$end/${_media.total}');
    } else {
      response.headers.removeAll(HttpHeaders.contentRangeHeader);
    }
  }

  Stream<List<int>> get bytes async* {
    for (final part in _parts) {
      yield* part.file.openRead(part.offset, part.offset + part.length);
    }
  }
}

class _Entry {
  _Entry(this.file, this.start, this.length);
  final File file;
  final int start;
  int length;
  int get end => start + length - 1;
}

class _Part {
  _Part(this.file, this.offset, this.length);
  final File file;
  final int offset;
  final int length;
}

class _Media {
  _Media(this.start, this.responseLength, this.total, this.headers);
  final int start;
  final int responseLength;
  final int total;
  final Map<String, String> headers;

  static _Media? fromResponse(HttpClientResponse response) {
    final encoding = response.headers.value(HttpHeaders.contentEncodingHeader);
    final length = response.contentLength;
    final type = response.headers.contentType;
    if (type != null &&
        type.primaryType != 'video' &&
        type.mimeType != 'application/octet-stream') {
      return null;
    }
    if (length <= 0 || (encoding != null && encoding != 'identity')) {
      return null;
    }
    int start;
    int total;
    if (response.statusCode == HttpStatus.ok) {
      if (response.headers.value(HttpHeaders.contentRangeHeader) != null) {
        return null;
      }
      start = 0;
      total = length;
    } else if (response.statusCode == HttpStatus.partialContent) {
      final match = RegExp(r'^bytes ([0-9]+)-([0-9]+)/([0-9]+)$').firstMatch(
          response.headers.value(HttpHeaders.contentRangeHeader) ?? '');
      if (match == null) return null;
      final first = int.tryParse(match[1]!);
      final last = int.tryParse(match[2]!);
      final size = int.tryParse(match[3]!);
      if (first == null ||
          last == null ||
          size == null ||
          first > last ||
          last >= size ||
          last - first + 1 != length) {
        return null;
      }
      start = first;
      total = size;
    } else {
      return null;
    }
    final headers = <String, String>{};
    for (final name in [
      HttpHeaders.contentTypeHeader,
      HttpHeaders.etagHeader,
      HttpHeaders.lastModifiedHeader
    ]) {
      final value = response.headers.value(name);
      if (value != null) headers[name] = value;
    }
    return _Media(start, length, total, headers);
  }

  bool sameEntity(_Media other) =>
      total == other.total &&
      headers[HttpHeaders.etagHeader] ==
          other.headers[HttpHeaders.etagHeader] &&
      headers[HttpHeaders.lastModifiedHeader] ==
          other.headers[HttpHeaders.lastModifiedHeader] &&
      headers[HttpHeaders.contentTypeHeader] ==
          other.headers[HttpHeaders.contentTypeHeader];

  bool matchesIfRange(String? value) =>
      value == null ||
      (!value.startsWith('W/') &&
          value.startsWith('"') &&
          value == headers[HttpHeaders.etagHeader]) ||
      (_isHttpDate(value) && value == headers[HttpHeaders.lastModifiedHeader]);

  static bool _isHttpDate(String value) {
    try {
      HttpDate.parse(value);
      return true;
    } on FormatException {
      return false;
    } on HttpException {
      return false;
    }
  }

  (int, int)? bounds(String? range) {
    if (range == null) return (0, total - 1);
    final sides = range.substring(6).split('-');
    if (sides[0].isEmpty) {
      final suffix = int.tryParse(sides[1]);
      if (suffix == null || suffix <= 0) return null;
      return (suffix >= total ? 0 : total - suffix, total - 1);
    }
    final start = int.tryParse(sides[0]);
    final requestedEnd = sides[1].isEmpty ? total - 1 : int.tryParse(sides[1]);
    if (start == null ||
        requestedEnd == null ||
        start >= total ||
        start > requestedEnd) {
      return null;
    }
    return (start, requestedEnd >= total ? total - 1 : requestedEnd);
  }
}
