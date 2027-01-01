/// Repairs image addresses that reached the request layer in a malformed form.
///
/// Older builds stored a few covers as `https:////host/path`: a
/// protocol-relative address (`//host/path`) was prefixed with `https://`
/// instead of being recognised as already starting with `//`. The HTTP client
/// rejects such an address, so the image never loads and the failure repeats on
/// every screen that shows the saved item.
///
/// Normalising at the request boundary also heals rows that are already in the
/// database, which a parser-only fix cannot reach.
library;

String normalizeImageUrl(String url) {
  var value = url.trim();
  if (value.isEmpty) return value;
  // Markup that embeds an address in a JavaScript string literal keeps escaped
  // slashes (`\/\/host\/path`); unescape before anything else.
  value = value.replaceAll(r'\/\/', '//').replaceAll(r'\/', '/');
  // A scheme followed by three or more slashes collapses to `scheme://host`.
  final malformed = RegExp(r'^([a-zA-Z][a-zA-Z\d+.-]*:)(/{3,})(.*)$')
      .firstMatch(value);
  if (malformed != null) {
    final rest = malformed.group(3)!.replaceFirst(RegExp(r'^/+'), '');
    return '${malformed.group(1)}//$rest';
  }
  if (value.startsWith('//')) return 'https:$value';
  return value;
}
