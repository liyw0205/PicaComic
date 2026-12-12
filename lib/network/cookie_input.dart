import 'dart:convert';

final _cookieAssignment = RegExp(
  r'''(?:^|[\s;,{])['"]?([A-Za-z_][A-Za-z0-9_.-]*|[0-9][A-Za-z0-9_.-]*(?=['"]?\s*=))['"]?\s*[:=]\s*(?:"([^"]*)"|'([^']*)'|([^\r\n;,}\]]*))''',
);
final _cookieName = RegExp(r'^[A-Za-z0-9_.-]+$');
final _cookieControls = RegExp(r'[\x00-\x1f\x7f]');
const _cookieAttributes = {
  'domain',
  'path',
  'expires',
  'max-age',
  'samesite',
  'secure',
  'httponly',
  'partitioned',
  'priority',
};
const _cookieExportMetadata = {
  'hostonly',
  'session',
  'storeid',
  'expirationdate',
  'name',
  'value',
  'key',
  'size',
};

/// Reads pasted Cookie headers, key/value text and browser JSON exports.
/// Cookie values are kept encoded; callers choose which names to import.
Map<String, String> parseCookieInput(String raw, {Set<String>? domains}) {
  final result = <String, String>{};
  final input = raw.replaceFirst('\ufeff', '').trim();

  bool matchesDomain(dynamic value) {
    if (domains == null || value == null || value == '') return true;
    if (value is! String) return false;
    final domain = value.toLowerCase().replaceFirst(RegExp(r'^\.'), '');
    return domains.any((host) => host.toLowerCase() == domain);
  }

  void add(String name, dynamic value) {
    name = name.trim();
    if (!_cookieName.hasMatch(name) ||
        _cookieAttributes.contains(name.toLowerCase()) ||
        (value is! String && value is! num)) {
      return;
    }
    final text = value.toString().trim();
    if (text.isEmpty || text.contains(';') || _cookieControls.hasMatch(text)) {
      return;
    }
    result[name] = text;
  }

  late void Function(String, int) readText;
  late void Function(dynamic, int) readJson;

  void field(String name, dynamic value, int depth) {
    if (depth > 8) return;
    final lower = name.toLowerCase();
    if (lower == 'cookie' || lower == 'set-cookie') {
      if (value is String) readText(value, depth + 1);
    } else {
      add(name, value);
    }
  }

  readText = (text, depth) {
    if (depth > 8) return;
    for (final line in text.split(RegExp(r'[\r\n]+'))) {
      final trimmed = line.trim();
      final header =
          RegExp(r'^(?:cookie|set-cookie)\s*:\s*', caseSensitive: false)
              .firstMatch(trimmed);
      if (header != null) {
        readText(trimmed.substring(header.end), depth + 1);
        continue;
      }
      for (final match in _cookieAssignment.allMatches(trimmed)) {
        field(match[1]!, match[2] ?? match[3] ?? match[4]!, depth + 1);
      }
    }
  };

  readJson = (value, depth) {
    if (depth > 8) return;
    if (value is String) {
      try {
        final decoded = jsonDecode(value);
        readJson(decoded, depth + 1);
      } on FormatException {
        readText(value, depth + 1);
      }
    } else if (value is List) {
      for (final item in value) {
        readJson(item, depth + 1);
      }
    } else if (value is Map) {
      final name = value['name'] ?? value['key'];
      if (name is String && value.containsKey('value')) {
        if (matchesDomain(value['domain'])) {
          field(name, value['value'], depth + 1);
        }
        return;
      }
      for (final entry in value.entries) {
        if (entry.key is! String) continue;
        final key = entry.key as String;
        if (_cookieExportMetadata.contains(key.toLowerCase())) continue;
        if (const {'cookies', 'headers'}.contains(key.toLowerCase())) {
          readJson(entry.value, depth + 1);
        } else if (entry.value is Map &&
            (entry.value as Map).containsKey('value')) {
          final cookie = entry.value as Map;
          if (matchesDomain(cookie['domain'])) {
            field(key, cookie['value'], depth + 1);
          }
        } else {
          field(key, entry.value, depth + 1);
        }
      }
    }
  };

  try {
    readJson(jsonDecode(input), 0);
  } on FormatException {
    readText(input, 0);
  }
  return result;
}
