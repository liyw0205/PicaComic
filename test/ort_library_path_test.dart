import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:pica_comic/foundation/page_translation/ort.dart';

void main() {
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
    expect(path, p.join(executable.parent.path, 'lib', 'libonnxruntime.so.1'));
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
}
