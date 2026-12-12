import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/network/missav/login_cookies.dart';

void main() {
  const cookies = {
    'missav_session': 'fixture-session%3D%3D',
    'remember_web_fixture': 'fixture-remember',
    'user_uuid': 'fixture-id',
    '123opaque': 'fixture-companion',
    'cf_clearance': 'fixture-clearance',
  };
  final header = cookies.entries.map((e) => '${e.key}=${e.value}').join('; ');
  for (final input in [
    header,
    'Cookie: $header',
    jsonEncode(cookies),
    jsonEncode({
      'headers': {'Cookie': header}
    }),
    jsonEncode(cookies.entries
        .map((e) => {'name': e.key, 'value': e.value, 'domain': '.missav.ai'})
        .toList()),
  ]) {
    test('imports supported cookie input ${input.substring(0, 12)}', () {
      expect(parseMissAvCookieInput(input), cookies);
    });
  }
  test('rejects foreign domains and does not import export metadata', () {
    expect(
        parseMissAvCookieInput(jsonEncode([
          {
            'name': 'missav_session',
            'value': 'foreign',
            'domain': 'other.test'
          },
          {'name': 'user_uuid', 'value': 'local', 'domain': 'missav.ai'},
        ])),
        {'user_uuid': 'local'});
    expect(parseMissAvCookieInput('garbage'), isEmpty);
  });
  test('only explicit business user state determines authentication', () {
    expect(missAvResponseAuthentication('{"user":{"name":null},"saved":false}'),
        true);
    expect(missAvResponseAuthentication('{"user":null}'), false);
    for (final body in [
      '<html><title>Just a moment...</title></html>',
      '{"success":true}',
      '{"user":"name"}',
      '{"user":[]}',
      '',
    ]) {
      expect(missAvResponseAuthentication(body), isNull);
    }
  });
}
