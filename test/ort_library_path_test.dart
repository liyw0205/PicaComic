import 'dart:ffi';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:pica_comic/foundation/page_translation/ort.dart';
import 'package:pica_comic/pages/reader/comic_reading_page.dart';

void main() {
  group('runtime library paths', () {
    late Directory temporary;
    late File executable;
    setUp(() async {
      temporary = await Directory.systemTemp.createTemp('ort-library-path-');
      executable =
          File(p.join(temporary.path, 'with spaces', 'bundle', 'pica_comic'));
      await executable.parent.create(recursive: true);
      await executable.writeAsString('executable fixture');
    });
    tearDown(() => temporary.delete(recursive: true));

    test('Android retains its existing native loader name', () {
      expect(OrtRuntime.defaultLibraryPath(operatingSystem: 'android'),
          'libonnxruntime.so');
    });

    test('Linux uses the executable bundle, not the working directory', () {
      final path = OrtRuntime.defaultLibraryPath(
          operatingSystem: 'linux', executablePath: executable.path);
      expect(
          path, p.join(executable.parent.path, 'lib', 'libonnxruntime.so.1'));
      expect(p.isAbsolute(path), isTrue);
      expect(path, isNot(startsWith(Directory.current.path)));
    });

    test('Linux resolves a relative installed launcher to the actual bundle',
        () async {
      final launcher = Link(p.join(temporary.path, 'pica_comic'));
      await launcher.create(p.relative(executable.path, from: temporary.path));
      expect(
          OrtRuntime.defaultLibraryPath(
              operatingSystem: 'linux', executablePath: launcher.path),
          p.join(executable.parent.path, 'lib', 'libonnxruntime.so.1'));
    });

    test('missing executable does not fall back to a system runtime name', () {
      expect(
          () => OrtRuntime.defaultLibraryPath(
              operatingSystem: 'linux',
              executablePath: p.join(temporary.path, 'missing')),
          throwsA(isA<FileSystemException>()));
    });

    test('relative executable paths are rejected instead of using the CWD', () {
      expect(
          () => OrtRuntime.defaultLibraryPath(
              operatingSystem: 'linux', executablePath: 'pica_comic'),
          throwsFormatException);
    });

    for (final platform in ['windows', 'macos', 'ios', 'unknown']) {
      test('$platform stays unsupported without an explicit runtime override',
          () {
        expect(
            () => OrtRuntime.defaultLibraryPath(
                operatingSystem: platform, executablePath: executable.path),
            throwsUnsupportedError);
      });
    }
  });

  group('translation capability', () {
    test('translation availability follows validated ABI coverage', () {
      for (final abi in Abi.values) {
        expect(OrtRuntime.supportsTranslation(abi),
            abi == Abi.androidArm64 || abi == Abi.linuxX64,
            reason: '$abi');
      }
    });
    test('reader tasks and restoration use the shared runtime capability', () {
      expect(ReaderTranslationTasks.available,
          OrtRuntime.supportsTranslation(Abi.current()));
    });
  });
}
