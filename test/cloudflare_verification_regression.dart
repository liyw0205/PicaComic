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

String browserFixture(int index, String script) {
  final fixture = browserCases[index];
  return '''(() => {
    const location = {origin: ${jsonEncode(fixture.origin)}};
    const window = ${fixture.staleOptions ? '{_cf_chl_opt: {}}' : '{}'};
    const document = {
      readyState: ${jsonEncode(fixture.state)},
      title: ${jsonEncode(fixture.title)},
      body: {},
      querySelector: (selector) => selector === '#challenge-stage' ? null :
        (${fixture.challenge ? '{}' : 'null'})
    };
    return ($script);
  })()''';
}

String stageFixture(String script,
        {required bool visible, required String text}) =>
    '''(() => {
    const location = {origin: 'https://missav.ai'};
    const window = {getComputedStyle: () => ({visibility: 'visible'})};
    const stage = {
      getClientRects: () => ${visible ? '[{}]' : '[]'},
      textContent: ${jsonEncode(text)}
    };
    const document = {
      readyState: 'interactive', title: 'MissAV', body: {},
      querySelector: (selector) => selector === '#challenge-stage' ? stage : null
    };
    return ($script);
  })()''';

// Runs the production WebView predicate without Flutter's test engine.
void main() {
  final script = cloudflareVerificationScript(
      Uri.parse('https://missav.ai/ja/new-releases?page=1'));
  final expressions = [
    for (var i = 0; i < browserCases.length; i++) browserFixture(i, script),
    stageFixture(script, visible: false, text: 'Verifying'),
    stageFixture(script, visible: true, text: ''),
    stageFixture(script, visible: true, text: 'Verifying'),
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
  ];
  if (failures.isNotEmpty) {
    throw StateError('Verification did not return: ${failures.join(', ')}');
  }
  if (values.skip(browserCases.length).join(',') != 'true,true,false') {
    throw StateError(
        'Hidden, empty or active challenge-stage was misclassified');
  }
  stdout.writeln(
      'Cloudflare browser verification: ${expressions.length} cases passed.');
}
