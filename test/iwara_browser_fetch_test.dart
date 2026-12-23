import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/network/iwara/browser_fetch.dart';

void main() {
  test('rendered JSON document is accepted without a clearance cookie', () {
    expect(IwaraBrowserDocument.isJsonBody('{"results":[]}'), isTrue);
    expect(IwaraBrowserDocument.isJsonBody('[1,2]'), isTrue);
    expect(IwaraBrowserDocument.isJsonBody('not json'), isFalse);
    expect(IwaraBrowserDocument.isJsonBody(''), isFalse);
    expect(
        IwaraBrowserDocument.isUsable(const IwaraBrowserResult(
            body: '{"results":[]}', challenge: false)),
        isTrue);
    expect(
        IwaraBrowserDocument.isUsable(const IwaraBrowserResult(
            body: '{"results":[]}', challenge: true)),
        isFalse);
    expect(
        IwaraBrowserDocument.isUsable(
            const IwaraBrowserResult(body: '<html>blocked</html>')),
        isFalse);
  });

  test('snapshot decoding handles double-encoded JSON and rejects junk', () {
    final snapshot = decodeIwaraSnapshot(jsonEncode(jsonEncode({
      'url': 'https://api.iwara.tv/videos',
      'title': '',
      'contentType': 'application/json',
      'status': 200,
      'text': '{"results":[]}',
      'challenge': false,
    })));
    expect(snapshot?['text'], '{"results":[]}');
    expect(snapshot?['contentType'], 'application/json');
    expect(IwaraBrowserDocument.isChallenge(snapshot!), isFalse);
    expect(decodeIwaraSnapshot('not json'), isNull);
    expect(decodeIwaraSnapshot(jsonEncode({'text': 'x'})), isNull);
    expect(decodeIwaraSnapshot(null), isNull);
  });
}
