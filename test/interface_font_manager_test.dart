import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/interface_font_manager.dart';
import 'package:pica_comic/foundation/interface_font_settings.dart';
import 'package:pica_comic/foundation/settings_schema.dart';
import 'fixtures/interface_font_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late String selectedId;
  late bool failSave;
  late bool failLoad;
  late List<String> loadedFamilies;
  late InterfaceFontManager manager;

  Uint8List fontBytes([int variation = 0]) => interfaceFontFixture(variation);

  InterfaceFontManager createManager() => InterfaceFontManager.forTesting(
        dataPath: root.path,
        selectedFontId: () => selectedId,
        saveSelection: (id) async {
          if (failSave) {
            throw const FileSystemException('settings write failed');
          }
          selectedId = id;
        },
        fontLoader: (family, bytes) async {
          if (failLoad && family.startsWith('PicaComicFont_')) {
            throw const FormatException('invalid font data');
          }
          loadedFamilies.add(family);
        },
      );

  setUp(() async {
    root = await Directory.systemTemp.createTemp('interface-font-');
    selectedId = '';
    failSave = false;
    failLoad = false;
    loadedFamilies = [];
    manager = createManager();
  });

  tearDown(() async {
    manager.dispose();
    await root.delete(recursive: true);
  });

  test('settings schema adds a default and validates font IDs', () {
    final defaults = List<String>.from(Appdata().settings);
    final oldSettings = defaults.sublist(0, interfaceFontSettingIndex);
    expect(
        SettingsSchema.decode(oldSettings, defaults)[interfaceFontSettingIndex],
        '');

    final invalid = List<String>.from(defaults)
      ..[interfaceFontSettingIndex] = '../font.ttf';
    expect(
      SettingsSchema.decode(invalid, defaults)[interfaceFontSettingIndex],
      '',
    );
    expect(
      () => SettingsSchema.decode(invalid, defaults, strict: true),
      throwsA(isA<FormatException>()),
    );

    final valid = List<String>.from(defaults)
      ..[interfaceFontSettingIndex] = 'a' * 64;
    expect(
        SettingsSchema.decode(valid, defaults,
            strict: true)[interfaceFontSettingIndex],
        'a' * 64);
  });

  test('import validates type and header without changing selected font',
      () async {
    await expectLater(
      manager.prepareImport('font.woff', fontBytes()),
      throwsA(isA<FormatException>()),
    );
    await expectLater(
      manager.prepareImport('font.ttf', Uint8List(12)),
      throwsA(isA<FormatException>()),
    );
    expect(selectedId, '');
    expect(manager.activeFontFamily, isNull);
    expect(loadedFamilies, isEmpty);
  });

  test('truncated directories and out-of-bounds tables are rejected', () async {
    final malformed = [
      Uint8List.fromList([0, 1, 0, 0, ...List<int>.filled(8, 0)]),
      fontBytes().sublist(0, 40),
    ];
    final outOfBounds = fontBytes();
    ByteData.sublistView(outOfBounds).setUint32(20, 0xffffffff);
    malformed.add(outOfBounds);
    for (final bytes in malformed) {
      await expectLater(manager.prepareImport('Bad.ttf', bytes),
          throwsA(isA<FormatException>()));
    }
    expect(loadedFamilies, isEmpty);
  });

  test('prepared preview does not install or select until confirmation',
      () async {
    final candidate =
        await manager.prepareImport('../sample/font.ttf', fontBytes());

    expect(candidate.name, '_sample_font');
    expect(
        candidate.previewFamily, InterfaceFontManager.familyFor(candidate.id));
    expect(loadedFamilies, [candidate.previewFamily]);
    expect(selectedId, '');
    expect(manager.activeFontFamily, isNull);
    expect(await manager.listFonts(), isEmpty);
  });

  test('successful import is atomic and restores the selected font', () async {
    final bytes = fontBytes();
    final candidate = await manager.prepareImport('Reader.ttf', bytes);
    final installed = await manager.installAndSelect(candidate);

    expect(await File(installed.path).readAsBytes(), bytes);
    expect(selectedId, sha256.convert(bytes).toString());
    expect(manager.activeFontFamily, installed.family);
    expect(manager.activeFontName, 'Reader');

    final restarted = createManager();
    await restarted.restore();
    expect(restarted.activeFontFamily, installed.family);
    expect(restarted.activeFontName, 'Reader');
    restarted.dispose();
  });

  test('font registration failure does not leave an installed file', () async {
    failLoad = true;
    await expectLater(manager.prepareImport('Broken.ttf', fontBytes()),
        throwsA(isA<FormatException>()));
    expect(selectedId, '');
    expect(manager.activeFontFamily, isNull);
    expect(await manager.listFonts(), isEmpty);
  });

  test('save failure preserves the prior font and removes a new import',
      () async {
    final original = await manager.prepareImport('Original.ttf', fontBytes());
    final installed = await manager.installAndSelect(original);
    final candidate = await manager.prepareImport('Next.ttf', fontBytes(1));
    failSave = true;

    await expectLater(manager.installAndSelect(candidate),
        throwsA(isA<FileSystemException>()));
    expect(selectedId, installed.id);
    expect(manager.activeFontFamily, installed.family);
    expect((await manager.listFonts()).map((font) => font.id), [installed.id]);
  });

  test('missing font falls back without destroying saved selection', () async {
    selectedId = 'b' * 64;

    await manager.restore();

    expect(selectedId, 'b' * 64);
    expect(manager.activeFontFamily, isNull);
    expect(manager.activeFontName, isNull);
  });

  test('selected font cannot be deleted; inactive fonts can', () async {
    final first = await manager.prepareImport('First.ttf', fontBytes());
    final firstFile = await manager.installAndSelect(first);
    final second = await manager.prepareImport('Second.ttf', fontBytes(1));
    await manager.installAndSelect(second);

    await expectLater(manager.delete(second.id), throwsA(isA<StateError>()));
    await manager.delete(firstFile.id);
    expect(await File(firstFile.path).exists(), isFalse);
    expect(selectedId, second.id);
  });

  test('duplicate contents retain the installed file name and load only once',
      () async {
    final first = await manager.prepareImport('Original.TTF', fontBytes());
    final installed = await manager.installAndSelect(first);
    final renamed = await manager.prepareImport('Renamed.otf', fontBytes());
    final duplicate = await manager.installAndSelect(renamed);
    expect(duplicate.path, installed.path);
    expect(duplicate.name, installed.name);
    expect(manager.activeFontName, 'Original');
    expect(await manager.listFonts(), hasLength(1));
    expect(loadedFamilies, hasLength(1));
  });

  test('corrupted saved file is not trusted even if its family is loaded',
      () async {
    final candidate = await manager.prepareImport('Custom.ttf', fontBytes());
    final installed = await manager.installAndSelect(candidate);
    await File(installed.path).writeAsBytes(fontBytes(1));
    await manager.restore();
    expect(selectedId, candidate.id);
    expect(manager.activeFontFamily, isNull);
  });

  test('OTF CFF tables can be imported', () async {
    final bytes = fontBytes();
    ByteData.sublistView(bytes).setUint32(0, 0x4f54544f);
    const glyfEntry = 12 + 5 * 16;
    bytes.setRange(glyfEntry, glyfEntry + 4, 'CFF '.codeUnits);
    final candidate = await manager.prepareImport('Custom.otf', bytes);
    await manager.installAndSelect(candidate);
    expect((await manager.listFonts()).single.extension, 'otf');
  });

  test(
      'selection writes are ordered and restore cannot overwrite a later choice',
      () async {
    final candidate = await manager.prepareImport('Custom.ttf', fontBytes());
    final installed = await manager.installAndSelect(candidate);
    final gate = Completer<void>();
    final started = Completer<void>();
    final ordered = InterfaceFontManager.forTesting(
      dataPath: root.path,
      selectedFontId: () => selectedId,
      fontLoader: (family, bytes) async {},
      saveSelection: (id) async {
        if (id.isEmpty) {
          started.complete();
          await gate.future;
        }
        selectedId = id;
      },
    );
    await ordered.restore();
    final firstSave = ordered.select('');
    await started.future;
    final restore = ordered.restore();
    final secondSave = ordered.select(installed.id);
    gate.complete();
    await Future.wait([firstSave, restore, secondSave]);
    expect(selectedId, installed.id);
    expect(ordered.activeFontFamily, installed.family);
    ordered.dispose();
  });
}
