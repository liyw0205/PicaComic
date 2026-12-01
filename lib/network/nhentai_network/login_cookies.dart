import '../cookie_input.dart';

const _nhentaiCookieNames = {
  'access_token',
  'refresh_token',
  'sessionid',
  'cf_clearance',
  'csrftoken',
  'api_key',
  'authorization',
};

Map<String, String> parseNhCookieInput(String raw) {
  final input = raw.trim();
  final parsed = parseCookieInput(input, domains: {'nhentai.net'});
  final cookies = <String, String>{
    for (final entry in parsed.entries)
      if (_nhentaiCookieNames.contains(entry.key.toLowerCase()))
        entry.key.toLowerCase(): entry.value,
  };
  final authorization = cookies.remove('authorization');
  if (authorization != null) {
    _readAuthorization(cookies, authorization);
  }
  if (cookies.isNotEmpty) return cookies;

  // Only an actual bare key may use this fallback, never malformed JSON/text.
  if (RegExp(r'^(?:Key|User|Bearer)\s+\S+$', caseSensitive: false)
      .hasMatch(input)) {
    _readAuthorization(cookies, input);
  } else if (RegExp(r'^[A-Za-z0-9._~+/%-]+={0,2}$').hasMatch(input) &&
      input != 'null' &&
      input != 'undefined') {
    cookies['api_key'] = input;
  }
  return cookies;
}

void _readAuthorization(Map<String, String> cookies, String value) {
  final match = RegExp(r'^(Key|User|Bearer)\s+(.+)$', caseSensitive: false)
      .firstMatch(value.trim());
  if (match == null) {
    cookies['api_key'] = value.trim();
    return;
  }
  final name = match[1]!.toLowerCase() == 'key' ? 'api_key' : 'access_token';
  cookies[name] = match[2]!.trim();
}
