import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

import '../tool/prepare_linux_arch.dart';

const _spec = '''name: pica_comic
description: A comic app.
version: 4.3.135+4438
flutter_to_arch:
  name: Pica Comic
  icon: icon.png
  categories: Utility
  keywords: Flutter;comic;
  url: https://example.invalid/pica
  depends: [gtk3, webkit2gtk-4.1]
''';

void main() {
  late Directory temporary;
  late Directory project;
  late Directory bundle;
  setUp(() async {
    temporary = await Directory.systemTemp.createTemp('arch-package-test-');
    project = await Directory('${temporary.path}/with spaces').create();
    bundle = await Directory('${project.path}/build/linux/x64/release/bundle')
        .create(recursive: true);
    await Directory('${bundle.path}/lib').create();
    await Directory('${bundle.path}/data').create();
    await File('${project.path}/pubspec.yaml').writeAsString(_spec);
    await File('${project.path}/icon.png').writeAsString('icon');
    await File('${bundle.path}/pica_comic')
        .writeAsString('#!/bin/sh\nexit 0\n');
    await File('${bundle.path}/lib/libfixture.so')
        .writeAsString('original library');
    await File('${bundle.path}/data/notice.txt')
        .writeAsString('original notice');
    await File('${bundle.path}/data/.hidden').writeAsString('hidden asset');
  });
  tearDown(() => temporary.delete(recursive: true));

  Future<ProcessResult> run(String command, List<String> args, {String? cwd}) =>
      Process.run(command, args, workingDirectory: cwd);

  test('prepares hashed source and fixed PKGBUILD without changing the bundle',
      () async {
    final output = await prepareLinuxArch(project);
    final archive = File('${output.path}/app.tar.gz');
    final digest = (await sha256.bind(archive.openRead()).first).toString();
    final pkgbuild = await File('${output.path}/PKGBUILD').readAsString();
    expect(pkgbuild, contains("sha256sums=('$digest')"));
    expect(pkgbuild, contains("options=('!strip' '!debug')"));
    expect(pkgbuild, isNot(contains('SKIP')));
    expect((await run('bash', ['-n', '${output.path}/PKGBUILD'])).exitCode, 0);
    final unpack = await Directory('${temporary.path}/unpacked').create();
    expect(
        (await run('tar', ['-xzf', archive.path, '-C', unpack.path])).exitCode,
        0);
    final pkgdir = await Directory('${temporary.path}/package root').create();
    final result = await Process.run('bash', [
      '-e',
      '-c',
      r'source "$1"; srcdir="$2"; pkgdir="$3"; package',
      'test',
      '${output.path}/PKGBUILD',
      unpack.path,
      pkgdir.path,
    ]);
    expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
    final link = Link('${pkgdir.path}/usr/bin/pica_comic');
    expect(await link.target(), 'pica_comic_pkg/pica_comic');
    expect(await File(link.path).exists(), isTrue);
    expect((await run('sh', [link.path])).exitCode, 0);
    final installed = '${pkgdir.path}/usr/bin/pica_comic_pkg';
    expect(await File('$installed/lib/libfixture.so').readAsString(),
        'original library');
    expect(await File('$installed/data/notice.txt').readAsString(),
        'original notice');
    expect(
        await File('$installed/data/.hidden').readAsString(), 'hidden asset');
    expect(await File('${bundle.path}/lib/libfixture.so').readAsString(),
        'original library');
    expect(await File('${bundle.path}/pica_comic').readAsString(),
        '#!/bin/sh\nexit 0\n');
    expect(await File('${bundle.path}/icon.png').exists(), isFalse);
    final docker = await File('${output.path}/Dockerfile').readAsString();
    expect(docker, contains("pacman -Syu 'gtk3' 'webkit2gtk-4.1'"));
    expect(docker, contains('makepkg -s --noconfirm'));
  });

  test('metadata is literal shell data, including quotes and substitutions',
      () async {
    final marker = '${temporary.path}/must-not-exist';
    final value = "Editor's \$(touch '$marker')";
    final file = File('${temporary.path}/PKGBUILD');
    await file.writeAsString(generateArchPkgBuild(
      name: 'pica_comic',
      description: value,
      version: '4.3.135',
      buildNumber: '4438',
      url: "https://example.invalid/?q='test'",
      dependencies: ['gtk3'],
      sourceSha256: 'a' * 64,
    ));
    final result = await run('bash', [
      '-e',
      '-c',
      r'source "$1"; printf "%s" "$pkgdesc"',
      'test',
      file.path
    ]);
    expect(result.exitCode, 0, reason: result.stderr.toString());
    expect(result.stdout, value);
    expect(await File(marker).exists(), isFalse);
  });

  test('repeated preparation replaces only generated Arch output', () async {
    final first = await prepareLinuxArch(project);
    await File('${first.path}/old.pkg.tar.zst').writeAsString('stale package');
    final second = await prepareLinuxArch(project);
    expect(await File('${second.path}/old.pkg.tar.zst').exists(), isFalse);
    expect(await File('${second.path}/app.tar.gz').exists(), isTrue);
    expect(
        (await Directory('${project.path}/build/linux').list().toList())
            .where((entity) => entity.path.contains('/.arch-')),
        isEmpty);
  });

  for (final invalid in [
    'name: invalid-name',
    'version: invalid',
    'version: 4.3.135',
    'version: 4.3.135+0',
    'description: null',
    '  depends: []',
    '  depends: ["gtk3; exit 0"]',
  ]) {
    test('rejects $invalid before deleting previous output', () async {
      final output =
          await Directory('${project.path}/build/linux/arch').create();
      await File('${output.path}/sentinel').writeAsString('keep');
      final key = invalid.trimLeft().split(':').first;
      final lines = _spec.split('\n');
      final index =
          lines.indexWhere((line) => line.trimLeft().startsWith('$key:'));
      lines[index] = invalid;
      await File('${project.path}/pubspec.yaml')
          .writeAsString(lines.join('\n'));
      await expectLater(prepareLinuxArch(project), throwsFormatException);
      expect(await File('${output.path}/sentinel').readAsString(), 'keep');
    });
  }

  test('missing icon preserves previous output and removes temporary staging',
      () async {
    final output = await Directory('${project.path}/build/linux/arch').create();
    await File('${output.path}/sentinel').writeAsString('keep');
    await File('${project.path}/icon.png').delete();
    await expectLater(
        prepareLinuxArch(project), throwsA(isA<FileSystemException>()));
    expect(await File('${output.path}/sentinel').readAsString(), 'keep');
    expect(
        (await Directory('${project.path}/build/linux').list().toList())
            .where((entity) => entity.path.contains('/.arch-')),
        isEmpty);
  });

  test('incomplete bundle stops before touching previous output', () async {
    final output = await Directory('${project.path}/build/linux/arch').create();
    await File('${output.path}/sentinel').writeAsString('keep');
    await Directory('${bundle.path}/lib').delete(recursive: true);
    await expectLater(
        prepareLinuxArch(project), throwsA(isA<FileSystemException>()));
    expect(await File('${output.path}/sentinel').readAsString(), 'keep');
  });
}
