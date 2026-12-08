import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_to_arch/flutter_to_arch.dart' as arch;
import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

String _literal(String value) => "'${value.replaceAll("'", "'\\''")}'";

String generateArchPkgBuild({
  required String name,
  required String description,
  required String version,
  required String buildNumber,
  required String url,
  required List<String> dependencies,
  required String sourceSha256,
}) =>
    '''pkgname=${_literal(name)}
pkgver=${_literal(version)}
pkgrel=${_literal(buildNumber)}
pkgdesc=${_literal(description)}
arch=('x86_64')
source=('app.tar.gz')
sha256sums=(${_literal(sourceSha256)})
url=${_literal(url)}
depends=(${dependencies.map(_literal).join(' ')})
# The bundle is already built; preserve pinned runtime bytes and notices.
options=('!strip' '!debug')
'''
    r'''
package() {
    cd "$srcdir"
    local appdir="$pkgdir/usr/bin/${pkgname}_pkg"
    install -Dm755 "app/$pkgname" "$appdir/$pkgname"
    install -d "$appdir/lib" "$appdir/data"
    cp -a app/lib/. "$appdir/lib/"
    cp -a app/data/. "$appdir/data/"
    install -Dm644 app/icon.png "$pkgdir/usr/share/icons/hicolor/64x64/apps/$pkgname.png"
    install -Dm644 app/app.desktop "$pkgdir/usr/share/applications/$pkgname.desktop"
    ln -s "${pkgname}_pkg/$pkgname" "$pkgdir/usr/bin/$pkgname"
}
''';

String _string(Map<dynamic, dynamic> values, String key) {
  final value = values[key];
  if (value is! String ||
      value.isEmpty ||
      value.contains(RegExp(r'[\r\n\x00]'))) {
    throw FormatException('Invalid Arch package field: $key');
  }
  return value;
}

Future<void> _run(String executable, List<String> arguments, String cwd) async {
  final result =
      await Process.run(executable, arguments, workingDirectory: cwd);
  if (result.exitCode != 0) {
    throw ProcessException(executable, arguments,
        '${result.stdout}\n${result.stderr}', result.exitCode);
  }
}

Future<Directory> prepareLinuxArch(Directory project) async {
  final root = project.absolute.path;
  final document =
      loadYaml(await File(p.join(root, 'pubspec.yaml')).readAsString());
  if (document is! Map || document['flutter_to_arch'] is! Map) {
    throw const FormatException('Missing Arch package configuration');
  }
  final config = document['flutter_to_arch'] as Map;
  final name = _string(document, 'name');
  final description = _string(document, 'description');
  final version = _string(document, 'version').split('+');
  if (!RegExp(r'^[a-z][a-z0-9_]*$').hasMatch(name) ||
      version.length != 2 ||
      !RegExp(r'^\d+\.\d+\.\d+$').hasMatch(version[0]) ||
      !RegExp(r'^[1-9]\d*$').hasMatch(version[1])) {
    throw const FormatException('Invalid Arch package name or version');
  }
  final displayName = _string(config, 'name');
  final icon = _string(config, 'icon');
  final categories = _string(config, 'categories');
  final keywords = _string(config, 'keywords');
  final url = _string(config, 'url');
  final rawDependencies = config['depends'];
  if (rawDependencies is! List ||
      rawDependencies.isEmpty ||
      rawDependencies.any((value) =>
          value is! String ||
          !RegExp(r'^[a-z0-9][a-z0-9@+_.:<>=-]*$').hasMatch(value))) {
    throw const FormatException('Invalid Arch package dependencies');
  }
  final dependencies = rawDependencies.cast<String>();
  final linux = Directory(p.join(root, 'build', 'linux'));
  final bundle = Directory(p.join(linux.path, 'x64', 'release', 'bundle'));
  if (!await File(p.join(bundle.path, name)).exists() ||
      !await Directory(p.join(bundle.path, 'lib')).exists() ||
      !await Directory(p.join(bundle.path, 'data')).exists()) {
    throw const FileSystemException('Linux release bundle is incomplete');
  }

  final scratch = await linux.createTemp('.arch-');
  try {
    await _run('cp', ['-a', bundle.path, p.join(scratch.path, 'app')], root);
    await File(p.join(root, icon))
        .copy(p.join(scratch.path, 'app', 'icon.png'));
    await File(p.join(scratch.path, 'app', 'app.desktop')).writeAsString(
        arch.generateDesktopFile(
            version[0], displayName, name, description, categories, keywords));
    await _run('tar', ['-czf', 'app.tar.gz', 'app'], scratch.path);
    final archive = File(p.join(scratch.path, 'app.tar.gz'));
    final digest = (await sha256.bind(archive.openRead()).first).toString();
    await File(p.join(scratch.path, 'PKGBUILD'))
        .writeAsString(generateArchPkgBuild(
      name: name,
      description: description,
      version: version[0],
      buildNumber: version[1],
      url: url,
      dependencies: dependencies,
      sourceSha256: digest,
    ));
    await File(p.join(scratch.path, 'Dockerfile')).writeAsString(
        arch.generateDockerFile(dependencies.map(_literal).join(' '), name,
            version[0], version[1]));
    await Directory(p.join(scratch.path, 'app')).delete(recursive: true);
    final output = Directory(p.join(linux.path, 'arch'));
    Directory? previous;
    if (await output.exists()) {
      previous = await linux.createTemp('.arch-previous-');
      await previous.delete();
      await output.rename(previous.path);
    }
    Directory published;
    try {
      published = await scratch.rename(output.path);
    } catch (_) {
      if (previous != null) await previous.rename(output.path);
      rethrow;
    }
    if (previous != null) await previous.delete(recursive: true);
    return published;
  } finally {
    if (await scratch.exists()) await scratch.delete(recursive: true);
  }
}

Future<void> main(List<String> arguments) async {
  if (arguments.isNotEmpty) {
    stderr.writeln('Usage: dart tool/prepare_linux_arch.dart');
    exitCode = 64;
    return;
  }
  final output =
      await prepareLinuxArch(Directory.fromUri(Platform.script.resolve('../')));
  stdout.writeln('Prepared ${output.path}');
}
