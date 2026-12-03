import 'package:flutter/services.dart';
import 'package:uuid/uuid.dart';

import 'scan.dart';
import 'location.dart';

class AndroidLocalDirectoryAccess implements LocalDirectoryAccess {
  AndroidLocalDirectoryAccess(this.tree, this.root,
      {MethodChannel channel = const MethodChannel('pica_comic/local_library')})
      : _channel = channel {
    location = LocalLibraryLocation.document(tree, root.reference, root.name);
    if (!root.isDirectory) throw const FormatException('Expected directory');
  }

  final String tree;
  final LocalDirectoryEntry root;
  final MethodChannel _channel;
  late final LocalLibraryLocation location;
  final _requests = <String>{};
  bool _closed = false;

  static Future<AndroidLocalDirectoryAccess?> pick(
      {MethodChannel channel =
          const MethodChannel('pica_comic/local_library')}) async {
    final result =
        await channel.invokeMapMethod<String, dynamic>('pickDirectory');
    if (result == null) return null;
    if (result['tree'] is! String ||
        result['reference'] is! String ||
        result['name'] is! String ||
        (result['name'] as String).isEmpty) {
      throw const FormatException('Invalid directory selection');
    }
    return AndroidLocalDirectoryAccess(
        result['tree'],
        LocalDirectoryEntry(result['reference'], result['name'],
            isDirectory: true),
        channel: channel);
  }

  Future<T?> _request<T>(String method, Map<String, Object> arguments) async {
    if (_closed) throw const LocalScanCancelled();
    final id = const Uuid().v4();
    _requests.add(id);
    try {
      final value = await _channel.invokeMethod<T>(
          method, {'tree': tree, 'requestId': id, ...arguments});
      if (_closed) throw const LocalScanCancelled();
      return value;
    } on PlatformException {
      if (_closed) throw const LocalScanCancelled();
      rethrow;
    } finally {
      _requests.remove(id);
    }
  }

  @override
  Stream<LocalDirectoryEntry> list(String directory) async* {
    location.identityReference(directory);
    final result = await _request<List<dynamic>>(
        'listDirectory', {'reference': directory});
    if (result == null || result.length > 50000) {
      throw const FormatException('Invalid directory response');
    }
    for (final entry in result) {
      if (_closed) throw const LocalScanCancelled();
      if (entry is! Map ||
          entry['reference'] is! String ||
          entry['name'] is! String ||
          entry['isDirectory'] is! bool) {
        throw const FormatException('Invalid directory entry');
      }
      location.identityReference(entry['reference']);
      yield LocalDirectoryEntry(entry['reference'], entry['name'],
          isDirectory: entry['isDirectory']);
    }
  }

  Future<Uint8List> readPage(String reference,
      {int maxBytes = 32 * 1024 * 1024}) async {
    location.identityReference(reference);
    if (maxBytes < 1 || maxBytes > 64 * 1024 * 1024) {
      throw ArgumentError.value(maxBytes, 'maxBytes');
    }
    final result = await _request<Uint8List>(
        'readPage', {'reference': reference, 'maxBytes': maxBytes});
    if (result == null || result.isEmpty || result.length > maxBytes) {
      throw const FormatException('Invalid local page response');
    }
    return result;
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await Future.wait([
      for (final id in _requests.toList())
        _channel.invokeMethod<void>('cancel', {'requestId': id})
    ]);
  }
}
