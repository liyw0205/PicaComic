import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show FontLoader;

import '../base.dart';
import '../network/network_logging.dart';
import '../tools/atomic_file.dart';
import 'app.dart';
import 'data_maintenance.dart';
import 'interface_font_settings.dart';
import 'log.dart';

typedef InterfaceFontLoader = Future<void> Function(
    String family, Uint8List bytes);

class InterfaceFontFile {
  const InterfaceFontFile({
    required this.id,
    required this.name,
    required this.extension,
    required this.sizeBytes,
    required this.path,
  });

  final String id;
  final String name;
  final String extension;
  final int sizeBytes;
  final String path;

  String get family => InterfaceFontManager.familyFor(id);
}

class InterfaceFontCandidate {
  const InterfaceFontCandidate({
    required this.id,
    required this.name,
    required this.extension,
    required this.bytes,
    required this.previewFamily,
  });

  final String id;
  final String name;
  final String extension;
  final Uint8List bytes;
  final String previewFamily;

  int get sizeBytes => bytes.length;
}

class InterfaceFontManager extends ChangeNotifier {
  InterfaceFontManager._({
    required String Function() dataPath,
    required InterfaceFontLoader fontLoader,
    required String Function() selectedFontId,
    required Future<void> Function(String id) saveSelection,
  })  : _dataPath = dataPath,
        _fontLoader = fontLoader,
        _readSelectedFontId = selectedFontId,
        _saveSelection = saveSelection;

  static final InterfaceFontManager instance = InterfaceFontManager._(
    dataPath: () => App.dataPath,
    fontLoader: _registerFont,
    selectedFontId: () => appdata.settings.length > interfaceFontSettingIndex
        ? appdata.settings[interfaceFontSettingIndex]
        : '',
    saveSelection: _saveAppSelection,
  );

  @visibleForTesting
  factory InterfaceFontManager.forTesting({
    required String dataPath,
    InterfaceFontLoader? fontLoader,
    required String Function() selectedFontId,
    required Future<void> Function(String id) saveSelection,
  }) =>
      InterfaceFontManager._(
        dataPath: () => dataPath,
        fontLoader: fontLoader ?? _registerFont,
        selectedFontId: selectedFontId,
        saveSelection: saveSelection,
      );

  final String Function() _dataPath;
  final InterfaceFontLoader _fontLoader;
  final String Function() _readSelectedFontId;
  final Future<void> Function(String id) _saveSelection;
  final Set<String> _loadedFontIds = {};
  final Map<String, Future<void>> _fontLoads = {};
  String? _activeFontFamily;
  String? _activeFontName;
  Future<void> _mutationQueue = Future<void>.value();

  String get selectedFontId => _readSelectedFontId();
  String? get activeFontFamily => _activeFontFamily;
  String? get activeFontName => _activeFontName;

  static String familyFor(String id) => 'PicaComicFont_$id';

  Directory get _fontDirectory => Directory('${_dataPath()}/fonts');

  static Future<void> _saveAppSelection(String id) =>
      DataMaintenance.run(() async {
        final data = appdata;
        final previousId = data.settings[interfaceFontSettingIndex];
        if (id == previousId) return;
        data.settings[interfaceFontSettingIndex] = id;
        try {
          await data.updateSettings(false);
        } catch (_) {
          data.settings[interfaceFontSettingIndex] = previousId;
          rethrow;
        }
      });

  static Future<void> _registerFont(String family, Uint8List bytes) async {
    final loader = FontLoader(family)
      ..addFont(Future.value(ByteData.sublistView(bytes)));
    await loader.load();
  }

  static String? _extension(String name) {
    final dot = name.lastIndexOf('.');
    if (dot < 0 || dot == name.length - 1) return null;
    final extension = name.substring(dot + 1).toLowerCase();
    return extension == 'ttf' || extension == 'otf' ? extension : null;
  }

  static String _safeDisplayName(String value) {
    var name = value
        .replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    name = name.replaceAll(RegExp(r'^\.+'), '').trim();
    if (name.isEmpty) return 'Custom font';
    return String.fromCharCodes(name.runes.take(32));
  }

  static bool _matchesHeader(Uint8List bytes) {
    if (bytes.length < 12) return false;
    return const [
      [0x00, 0x01, 0x00, 0x00],
      [0x4f, 0x54, 0x54, 0x4f],
      [0x74, 0x72, 0x75, 0x65],
      [0x74, 0x79, 0x70, 0x31],
    ].any((signature) =>
        bytes[0] == signature[0] &&
        bytes[1] == signature[1] &&
        bytes[2] == signature[2] &&
        bytes[3] == signature[3]);
  }

  static bool _hasValidTables(Uint8List bytes) {
    if (!_matchesHeader(bytes)) return false;
    final data = ByteData.sublistView(bytes);
    final count = data.getUint16(4);
    final directoryEnd = 12 + count * 16;
    if (count == 0 || count > 256 || directoryEnd > bytes.length) return false;
    final tables = <String, int>{};
    for (var i = 0; i < count; i++) {
      final start = 12 + i * 16;
      final tag = String.fromCharCodes(bytes.sublist(start, start + 4));
      final offset = data.getUint32(start + 8);
      final length = data.getUint32(start + 12);
      if (tables.containsKey(tag) ||
          offset < directoryEnd ||
          offset > bytes.length ||
          length > bytes.length - offset) {
        return false;
      }
      tables[tag] = length;
    }
    for (final entry in const {
      'head': 54,
      'hhea': 36,
      'maxp': 6,
      'cmap': 4,
      'hmtx': 4
    }.entries) {
      if ((tables[entry.key] ?? 0) < entry.value) return false;
    }
    return (tables.containsKey('glyf') && tables.containsKey('loca')) ||
        tables.containsKey('CFF ') ||
        tables.containsKey('CFF2');
  }

  static bool _isValidFontBytes(String id, Uint8List bytes) =>
      bytes.length >= 12 &&
      bytes.length <= interfaceFontMaxBytes &&
      sha256.convert(bytes).toString() == id &&
      _hasValidTables(bytes);

  Future<InterfaceFontCandidate> prepareImport(
      String fileName, List<int> sourceBytes) async {
    final extension = _extension(fileName);
    if (extension == null) {
      throw const FormatException('Unsupported font type');
    }
    if (sourceBytes.length < 12 || sourceBytes.length > interfaceFontMaxBytes) {
      throw const FormatException('Invalid font size');
    }
    final bytes = Uint8List.fromList(sourceBytes).asUnmodifiableView();
    if (!_hasValidTables(bytes)) {
      throw const FormatException('Invalid font file');
    }
    final id = sha256.convert(bytes).toString();
    final previewFamily = familyFor(id);
    await _ensureFontLoaded(id, bytes);
    return InterfaceFontCandidate(
      id: id,
      name: _safeDisplayName(fileName.substring(0, fileName.lastIndexOf('.'))),
      extension: extension,
      bytes: bytes,
      previewFamily: previewFamily,
    );
  }

  Future<List<InterfaceFontFile>> listFonts() async {
    final directory = _fontDirectory;
    if (!await directory.exists()) return const [];
    final result = <InterfaceFontFile>[];
    const pattern = r'^([a-f0-9]{64})(?:_(.+))?\.(ttf|otf)$';
    await for (final entity in directory.list(followLinks: false)) {
      if (entity is! File) continue;
      final fileName = entity.uri.pathSegments.last;
      final match = RegExp(pattern, caseSensitive: false).firstMatch(fileName);
      if (match == null) continue;
      try {
        final size = await entity.length();
        if (size < 12 || size > interfaceFontMaxBytes) continue;
        result.add(InterfaceFontFile(
          id: match.group(1)!.toLowerCase(),
          name: _safeDisplayName(match.group(2) ?? 'Custom font'),
          extension: match.group(3)!.toLowerCase(),
          sizeBytes: size,
          path: entity.path,
        ));
      } on FileSystemException {
        // The file may have been removed while the font list was loading.
      }
    }
    result.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return result;
  }

  Future<T> _mutate<T>(Future<T> Function() operation) {
    final data = appdata;
    final result = _mutationQueue.then((_) {
      // Isolated managers own their injected persistence, not global app data.
      if (!identical(this, instance)) return operation();
      return DataMaintenance.run(() {
        if (!identical(data, appdata)) {
          throw StateError('Application data changed during font operation');
        }
        return operation();
      });
    });
    _mutationQueue =
        result.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return result;
  }

  Future<InterfaceFontFile> installAndSelect(
          InterfaceFontCandidate candidate) =>
      _mutate(() async {
        final extension = candidate.extension.toLowerCase();
        if ((extension != 'ttf' && extension != 'otf') ||
            !_isValidFontBytes(candidate.id, candidate.bytes)) {
          throw const FormatException('Invalid font candidate');
        }
        var name = _safeDisplayName(candidate.name);
        var storedExtension = extension;
        final directory = _fontDirectory;
        await directory.create(recursive: true);
        final existing = await _findFontRecord(candidate.id);
        var file = existing == null ? null : File(existing.path);
        if (existing != null) {
          name = existing.name;
          storedExtension = existing.extension;
        }
        var created = false;
        if (file == null) {
          file = File(
              '${directory.path}${Platform.pathSeparator}${candidate.id}_$name.$extension');
          await writeBytesFileAtomically(file, candidate.bytes);
          created = true;
        }

        try {
          await _ensureFontLoaded(candidate.id, candidate.bytes);
          await _saveSelection(candidate.id);
        } catch (_) {
          if (created && await file.exists()) {
            try {
              await file.delete();
            } catch (_) {
              // A failed cleanup does not change the active or saved font.
            }
          }
          rethrow;
        }

        _activeFontFamily = familyFor(candidate.id);
        _activeFontName = name;
        notifyListeners();
        return InterfaceFontFile(
          id: candidate.id,
          name: name,
          extension: storedExtension,
          sizeBytes: candidate.sizeBytes,
          path: file.path,
        );
      });

  Future<String> loadFont(String id) async {
    return (await _loadFontRecord(id)).family;
  }

  Future<InterfaceFontFile> _loadFontRecord(String id) async {
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(id)) {
      throw const FormatException('Invalid font identifier');
    }
    final record = await _findFontRecord(id);
    if (record == null) throw const FileSystemException('Font is unavailable');
    final bytes = await File(record.path).readAsBytes();
    if (!_isValidFontBytes(id, bytes)) {
      throw const FormatException('Font integrity check failed');
    }
    await _ensureFontLoaded(id, bytes);
    return record;
  }

  Future<void> select(String id) => _mutate(() async {
        String? nextFamily;
        String? nextName;
        if (id.isNotEmpty) {
          final font = await _loadFontRecord(id);
          nextFamily = font.family;
          nextName = font.name;
        }

        await _saveSelection(id);
        _activeFontFamily = nextFamily;
        _activeFontName = nextName;
        notifyListeners();
      });

  Future<void> restore() => _mutate(() async {
        _activeFontFamily = null;
        _activeFontName = null;
        final id = selectedFontId;
        if (id.isNotEmpty) {
          try {
            final font = await _loadFontRecord(id);
            _activeFontFamily = font.family;
            _activeFontName = font.name;
          } catch (error, stack) {
            LogManager.addLog(
              LogLevel.warning,
              'InterfaceFont',
              'Configured interface font is unavailable; using the system font.'
                  '\n${safeNetworkError(error)}\n$stack',
            );
          }
        }
        notifyListeners();
      });

  /// Called inside the app's serialized clear-data operation.
  Future<void> clearLocalFiles() async {
    if (!DataMaintenance.ownsScope) {
      throw StateError('Font reset requires the data maintenance scope');
    }
    final directory = _fontDirectory;
    if (await directory.exists()) await directory.delete(recursive: true);
    _activeFontFamily = null;
    _activeFontName = null;
    notifyListeners();
  }

  Future<void> delete(String id) => _mutate(() async {
        if (id == selectedFontId) {
          throw StateError('Select another font before deleting this font');
        }
        final files = (await listFonts()).where((font) => font.id == id);
        for (final font in files) {
          await File(font.path).delete();
        }
        notifyListeners();
      });

  Future<InterfaceFontFile?> _findFontRecord(String id) async {
    for (final font in await listFonts()) {
      if (font.id != id) continue;
      final file = File(font.path);
      try {
        final bytes = await file.readAsBytes();
        if (_isValidFontBytes(id, bytes)) return font;
      } on FileSystemException {
        // Continue in case another file with the same font ID is available.
      }
    }
    return null;
  }

  Future<void> _ensureFontLoaded(String id, Uint8List bytes) {
    if (_loadedFontIds.contains(id)) return Future<void>.value();
    return _fontLoads.putIfAbsent(
        id,
        () => Future<void>(() async {
              try {
                await _fontLoader(familyFor(id), bytes);
                _loadedFontIds.add(id);
              } finally {
                _fontLoads.remove(id);
              }
            }));
  }
}
