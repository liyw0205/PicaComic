import 'dart:convert';
import 'dart:io';

import 'scan.dart';

class LocalLibraryLocation {
  LocalLibraryLocation._(this.root, this.tree, this.key) {
    if (root.name.isEmpty) throw const FormatException('Empty directory name');
  }

  factory LocalLibraryLocation.file(String path, String name) {
    final uri = _fileUri(path);
    final reference = Directory.fromUri(uri).path;
    return LocalLibraryLocation._(
        LocalDirectoryEntry(reference, name, isDirectory: true),
        null,
        jsonEncode([
          'file',
          Platform.isWindows ? reference.toLowerCase() : reference
        ]));
  }

  factory LocalLibraryLocation.document(
      String tree, String reference, String name) {
    final uri = _treeUri(tree);
    final root = Uri.parse(reference);
    _validateDocument(uri, root);
    if (root.pathSegments[3] != uri.pathSegments[1]) {
      throw const FormatException(
          'Directory root does not match document tree');
    }
    return LocalLibraryLocation._(
        LocalDirectoryEntry(reference, name, isDirectory: true),
        tree,
        jsonEncode(['document', uri.authority, uri.pathSegments[1]]));
  }

  final LocalDirectoryEntry root;
  final String? tree;
  final String key;
  bool get isDocument => tree != null;

  /// File positions survive root reattachment; document IDs stay provider-owned.
  String identityReference(String reference) {
    if (tree != null) {
      final uri = Uri.parse(reference);
      _validateDocument(_treeUri(tree!), uri);
      return uri.pathSegments[3];
    }
    final uri = _fileUri(reference);
    final base = _fileUri(root.reference)
        .pathSegments
        .where((part) => part.isNotEmpty)
        .toList();
    final parts = uri.pathSegments.where((part) => part.isNotEmpty).toList();
    bool equal(String a, String b) =>
        Platform.isWindows ? a.toLowerCase() == b.toLowerCase() : a == b;
    if (uri.authority != _fileUri(root.reference).authority ||
        parts.length < base.length ||
        base.indexed.any((part) => !equal(part.$2, parts[part.$1]))) {
      throw const FormatException('File lies outside its registered directory');
    }
    return jsonEncode(parts.skip(base.length).toList());
  }

  Map<String, Object> toJson() => {
        'reference': root.reference,
        'name': root.name,
        if (tree != null) 'tree': tree!
      };

  factory LocalLibraryLocation.fromJson(Map<String, dynamic> data) =>
      data['tree'] == null
          ? LocalLibraryLocation.file(data['reference'], data['name'])
          : LocalLibraryLocation.document(
              data['tree'], data['reference'], data['name']);

  static Uri _fileUri(String reference) {
    final parsed = Uri.tryParse(reference);
    final windowsDrive = Platform.isWindows &&
        parsed?.scheme.length == 1 &&
        reference.length > 2 &&
        (reference[2] == '/' || reference[2] == '\\');
    if (reference.isEmpty ||
        parsed == null ||
        (parsed.scheme == 'file' && (parsed.hasQuery || parsed.hasFragment)) ||
        (parsed.hasScheme && parsed.scheme != 'file' && !windowsDrive)) {
      throw const FormatException('Expected a local file reference');
    }
    final directory = parsed.scheme == 'file'
        ? Directory.fromUri(parsed)
        : Directory(reference);
    return directory.absolute.uri.normalizePath();
  }

  static Uri _treeUri(String reference) {
    final uri = Uri.parse(reference);
    if (uri.scheme != 'content' ||
        uri.authority.isEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        uri.pathSegments.length != 2 ||
        uri.pathSegments[0] != 'tree' ||
        uri.pathSegments[1].isEmpty) {
      throw const FormatException('Expected a document tree reference');
    }
    return uri;
  }

  static void _validateDocument(Uri tree, Uri document) {
    final parts = document.pathSegments;
    if (document.scheme != 'content' ||
        document.authority != tree.authority ||
        document.hasQuery ||
        document.hasFragment ||
        parts.length != 4 ||
        parts[0] != 'tree' ||
        parts[1] != tree.pathSegments[1] ||
        parts[2] != 'document' ||
        parts[3].isEmpty) {
      throw const FormatException('Document is outside its registered tree');
    }
  }
}
