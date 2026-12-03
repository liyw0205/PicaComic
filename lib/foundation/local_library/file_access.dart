import 'dart:io';

import 'scan.dart';

class LocalFileDirectoryAccess implements LocalDirectoryAccess {
  @override
  Stream<LocalDirectoryEntry> list(String directory) async* {
    final uri = Uri.tryParse(directory);
    final windowsDrive = Platform.isWindows &&
        uri?.scheme.length == 1 &&
        directory.length > 2 &&
        (directory[2] == '\\' || directory[2] == '/');
    if (uri != null && uri.hasScheme && uri.scheme != 'file' && !windowsDrive) {
      throw ArgumentError('A file directory cannot read document references');
    }
    final root =
        uri?.scheme == 'file' ? Directory.fromUri(uri!) : Directory(directory);
    await for (final entity in root.list(followLinks: false)) {
      if (entity is! File && entity is! Directory) continue;
      final name =
          entity.uri.pathSegments.where((part) => part.isNotEmpty).last;
      yield LocalDirectoryEntry(entity.path, name,
          isDirectory: entity is Directory);
    }
  }
}
