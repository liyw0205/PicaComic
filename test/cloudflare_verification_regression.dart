import 'dart:convert';
import 'dart:io';

import 'package:pica_comic/network/cloudflare_session.dart';

const browserCases = [
  (
    name: 'verified while third-party resources load',
    state: 'interactive',
    title: 'MissAV',
    challenge: false,
    staleOptions: false,
    origin: 'https://missav.ai',
    expected: true
  ),
  (
    name: 'verified with stale challenge globals',
    state: 'complete',
    title: 'MissAV',
    challenge: false,
    staleOptions: true,
    origin: 'https://missav.ai',
    expected: true
  ),
  (
    name: 'verified complete page',
    state: 'complete',
    title: 'MissAV',
    challenge: false,
    staleOptions: false,
    origin: 'https://missav.ai',
    expected: true
  ),
  (
    name: 'document still loading',
    state: 'loading',
    title: 'MissAV',
    challenge: false,
    staleOptions: false,
    origin: 'https://missav.ai',
    expected: false
  ),
  (
    name: 'active challenge title',
    state: 'interactive',
    title: 'Just a moment...',
    challenge: false,
    staleOptions: true,
    origin: 'https://missav.ai',
    expected: false
  ),
  (
    name: 'active challenge form',
    state: 'complete',
    title: 'MissAV',
    challenge: true,
    staleOptions: false,
    origin: 'https://missav.ai',
    expected: false
  ),
  (
    name: 'foreign origin',
    state: 'complete',
    title: 'MissAV',
    challenge: false,
    staleOptions: false,
    origin: 'https://other.test',
    expected: false
  ),
];

const documentCases = [
  (
    name: '502 is not verified when WebView omits responseStatus',
    title: 'missav.ai | 502: Bad gateway',
    text:
        'Bad gateway Error code 502 Browser Working Cloudflare Working Host Error',
    status: 0,
    navigated: true,
    challengeScript: false,
    expected: false
  ),
  (
    name: 'observed localized challenge without legacy DOM markers',
    title: '\u8bf7\u7a0d\u5019\u2026',
    text: 'Security verification',
    status: 403,
    navigated: true,
    challengeScript: true,
    expected: false
  ),
  (
    name: 'localized challenge even with a successful status',
    title: '\u8bf7\u7a0d\u5019\u2026',
    text: 'Security verification',
    status: 200,
    navigated: true,
    challengeScript: false,
    expected: false
  ),
  (
    name: 'challenge script with an unrecognized title',
    title: 'Security check',
    text: 'Security verification',
    status: 200,
    navigated: true,
    challengeScript: true,
    expected: false
  ),
  (
    name: '403 with a normal-looking title',
    title: 'MissAV',
    text: 'Access denied',
    status: 403,
    navigated: true,
    challengeScript: false,
    expected: false
  ),
  (
    name: '404 is not successful verification',
    title: 'MissAV',
    text: 'Not found',
    status: 404,
    navigated: true,
    challengeScript: false,
    expected: false
  ),
  (
    name: 'initial blank document with an old clearance',
    title: 'MissAV',
    text: '',
    status: 0,
    navigated: false,
    challengeScript: false,
    expected: false
  ),
  (
    name: 'received document is not yet interactive',
    title: 'MissAV',
    text: 'Video list',
    status: 200,
    navigated: false,
    challengeScript: false,
    expected: false
  ),
  (
    name: 'blank successful document',
    title: 'MissAV',
    text: '  ',
    status: 200,
    navigated: true,
    challengeScript: false,
    expected: false
  ),
  (
    name: 'browser without responseStatus still requires a loaded document',
    title: 'MissAV',
    text: 'Video list',
    status: null,
    navigated: true,
    challengeScript: false,
    expected: true
  ),
];

String browserFixture(int index, String script,
    {String? title,
    String text = 'Video list',
    int? status = 200,
    bool navigated = true,
    bool challengeScript = false}) {
  final fixture = browserCases[index];
  return '''(() => {
    const location = {origin: ${jsonEncode(fixture.origin)}};
    const window = ${fixture.staleOptions ? '{_cf_chl_opt: {}}' : '{}'};
    const performance = {getEntriesByType: () => [{
      responseStart: ${navigated ? 100 : 0},
      domInteractive: ${navigated ? 200 : 0},
      responseStatus: ${jsonEncode(status)}
    }]};
    const document = {
      readyState: ${jsonEncode(fixture.state)},
      title: ${jsonEncode(title ?? fixture.title)},
      body: {innerText: ${jsonEncode(text)}},
      querySelector: (selector) => selector === '#challenge-stage' ? null :
        selector === '#cf-error-details' && ${jsonEncode(text.contains('Error code'))}
          ? {textContent: ${jsonEncode(text)}} :
        selector.startsWith('script[') ?
        (${challengeScript ? '{}' : 'null'}) :
        (${fixture.challenge ? '{}' : 'null'})
    };
    return ($script);
  })()''';
}

String documentFixture(int index, String script) {
  final fixture = documentCases[index];
  return browserFixture(2, script,
      title: fixture.title,
      text: fixture.text,
      status: fixture.status,
      navigated: fixture.navigated,
      challengeScript: fixture.challengeScript);
}

String stageFixture(String script,
        {required bool visible, required String text}) =>
    '''(() => {
    const location = {origin: 'https://missav.ai'};
    const window = {getComputedStyle: () => ({visibility: 'visible'})};
    const performance = {getEntriesByType: () => [{
      responseStart: 100, domInteractive: 200, responseStatus: 200
    }]};
    const stage = {
      getClientRects: () => ${visible ? '[{}]' : '[]'},
      textContent: ${jsonEncode(text)}
    };
    const document = {
      readyState: 'interactive', title: 'MissAV', body: {innerText: 'Video list'},
      querySelector: (selector) => selector === '#challenge-stage' ? stage : null
    };
    return ($script);
  })()''';

// Runs the production WebView predicate without Flutter's test engine.
void main() {
  final uri = Uri.parse('https://missav.ai/ja/new-releases?page=1');
  final script = cloudflareVerificationScript(uri);
  final fastScript = cloudflareFastVerificationScript(uri);
  final expressions = [
    for (var i = 0; i < browserCases.length; i++) browserFixture(i, script),
    for (var i = 0; i < documentCases.length; i++) documentFixture(i, script),
    stageFixture(script, visible: false, text: 'Verifying'),
    stageFixture(script, visible: true, text: ''),
    stageFixture(script, visible: true, text: 'Verifying'),
    // Fast script: fires on a received 200 response before DOM interactive /
    // body text, but still rejects challenge pages, errors and blank navigation.
    browserFixture(0, fastScript),
    browserFixture(3, fastScript),
    browserFixture(4, fastScript),
    browserFixture(5, fastScript),
    browserFixture(6, fastScript),
    documentFixture(0, fastScript),
    documentFixture(1, fastScript),
    documentFixture(4, fastScript),
    documentFixture(5, fastScript),
    documentFixture(6, fastScript),
    documentFixture(7, fastScript),
    documentFixture(9, fastScript),
  ];
  final result = Process.runSync('node', [
    '-e',
    'const vm = require("node:vm"); '
        'const expressions = JSON.parse(process.argv[1]); '
        'process.stdout.write(JSON.stringify(expressions.map(source => '
        'vm.runInNewContext(source, {}, {timeout: 1000}))));',
    jsonEncode(expressions),
  ]);
  if (result.exitCode != 0) throw StateError('${result.stderr}');
  final values = jsonDecode(result.stdout as String) as List;
  final failures = [
    for (var i = 0; i < browserCases.length; i++)
      if (values[i] != browserCases[i].expected) browserCases[i].name,
    for (var i = 0; i < documentCases.length; i++)
      if (values[browserCases.length + i] != documentCases[i].expected)
        documentCases[i].name,
  ];
  if (failures.isNotEmpty) {
    throw StateError('Verification did not return: ${failures.join(', ')}');
  }
  final stageStart = browserCases.length + documentCases.length;
  if (values.skip(stageStart).take(3).join(',') != 'true,true,false') {
    throw StateError(
        'Hidden, empty or active challenge-stage was misclassified');
  }
  final fastStart = stageStart + 3;
  final fastExpected = [
    true,   // browserFixture(0): interactive 200 with no challenge
    true,   // browserFixture(3): response received before DOM interactive
    false,  // browserFixture(4): active challenge title
    false,  // browserFixture(5): active challenge form
    false,  // browserFixture(6): foreign origin
    false,  // documentFixture(0): 502
    false,  // documentFixture(1): localized challenge
    false,  // documentFixture(4): 403
    false,  // documentFixture(5): 404
    false,  // documentFixture(6): initial blank navigation
    false,  // documentFixture(7): response not yet received
    true,   // documentFixture(9): blank 200 document
  ];
  final fastActual = values.skip(fastStart).toList();
  if (fastActual.length != fastExpected.length ||
      fastActual.join(',') != fastExpected.join(',')) {
    throw StateError(
        'Fast verification script misclassified: $fastActual vs $fastExpected');
  }
  stdout.writeln(
      'Cloudflare browser verification: ${expressions.length} cases passed.');
}
