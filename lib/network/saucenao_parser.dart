part of 'saucenao.dart';

Uri? _safeSauceNaoUri(String value, {Uri? base}) {
  if (value.isEmpty ||
      value.startsWith('#') ||
      value.length > 8192 ||
      RegExp(r'[\x00-\x20\x7f]').hasMatch(value)) return null;
  try {
    final uri = base == null ? Uri.parse(value) : base.resolve(value);
    if (!const {'http', 'https'}.contains(uri.scheme) ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty) return null;
    return uri;
  } on FormatException {
    return null;
  }
}

String _sauceNaoText(dom.Element? element) {
  if (element == null) return '';
  final copy = element.clone(true);
  for (final node in copy.querySelectorAll('script, style')) {
    node.remove();
  }
  for (final br in copy.querySelectorAll('br')) {
    br.replaceWith(dom.Text(' '));
  }
  return copy.text.replaceAll(RegExp(r'\s+'), ' ').trim();
}

// HTML field names follow the fixed CCBKV TraceApi; results are SauceNAO-only.
List<SauceNaoResult> parseSauceNaoHtml(String value) {
  if (value.isEmpty ||
      utf8.encode(value).length > SauceNaoClient.maxHtmlBytes) {
    throw const SauceNaoError(SauceNaoFailure.invalidResponse);
  }
  final document = html.parse(value);
  final title = _sauceNaoText(document.querySelector('title')).toLowerCase();
  if (document.querySelector(
              '#challenge-running, #cf-chl-widget, .g-recaptcha, .h-captcha, '
              'script[src*="challenge-platform"]') !=
          null ||
      title.contains('just a moment') ||
      title.contains('attention required')) {
    throw const SauceNaoError(SauceNaoFailure.verification);
  }
  final serverError = document
      .querySelectorAll('.servererror')
      .map(_sauceNaoText)
      .where((e) => e.isNotEmpty)
      .join(' ')
      .toLowerCase();
  if (serverError.isNotEmpty) {
    final failure =
        serverError.contains('limit') || serverError.contains('too many')
            ? SauceNaoFailure.rateLimited
            : serverError.contains('api key') || serverError.contains('api_key')
                ? SauceNaoFailure.invalidKey
                : SauceNaoFailure.service;
    throw SauceNaoError(failure);
  }
  final tables = document.querySelectorAll('.resulttable');
  final results = <SauceNaoResult>[];
  for (final table in tables.take(10)) {
    final title = _sauceNaoText(table.querySelector('.resulttitle'));
    final details = table
        .querySelectorAll('.resultcontentcolumn')
        .map(_sauceNaoText)
        .where((e) => e.isNotEmpty)
        .join('\n');
    final similarityText =
        _sauceNaoText(table.querySelector('.resultsimilarityinfo'));
    final parsed = double.tryParse(similarityText.replaceAll('%', '').trim());
    final similarity =
        parsed != null && parsed.isFinite && parsed >= 0 && parsed <= 100
            ? parsed
            : null;
    final links = <Uri>{};
    for (final a in table.querySelectorAll(
        '.resultmatchinfo a, .resultcontentcolumn a, .resulttitle a')) {
      final uri = _safeSauceNaoUri(a.attributes['href']?.trim() ?? '',
          base: SauceNaoClient.endpoint);
      if (uri == null ||
          (uri.host == SauceNaoClient.endpoint.host &&
              uri.path.endsWith('/lookup.php'))) continue;
      links.add(uri);
    }
    final img = table.querySelector('.resultimage img');
    Uri? thumbnail;
    if (img != null) {
      for (final key in const ['data-src2', 'data-src', 'src']) {
        final candidate = _safeSauceNaoUri(img.attributes[key]?.trim() ?? '',
            base: SauceNaoClient.endpoint);
        if (candidate != null) {
          thumbnail = candidate.path.endsWith('/images/static/hidden.png')
              ? null
              : candidate;
          break;
        }
      }
    }
    if (title.isEmpty && details.isEmpty && links.isEmpty) continue;
    results.add(SauceNaoResult(
        title: title,
        details: details,
        similarity: similarity,
        thumbnail: thumbnail,
        links: links));
  }
  if (results.isNotEmpty) return List.unmodifiable(results);
  final empty = document.querySelector('#noresults, .resultnotfound');
  final text = _sauceNaoText(empty ?? document.body).toLowerCase();
  if (tables.isEmpty &&
      title.contains('saucenao') &&
      (empty != null ||
          document.querySelector('form[action*="search.php"]') != null) &&
      RegExp(r'no (?:matching |relevant )?results(?: were)? (?:found|returned)|no relevant matches (?:were )?found')
          .hasMatch(text)) return const [];
  throw const SauceNaoError(SauceNaoFailure.invalidResponse);
}
