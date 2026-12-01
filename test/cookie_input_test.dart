import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/network/cookie_input.dart';

void main() {
  for (final input in [
    'ipb_member_id=12345; ipb_pass_hash=fixture-hash; igneous=fixture-igneous',
    'ipb_member_id=12345\nipb_pass_hash=fixture-hash\nigneous=fixture-igneous',
    'ipb_member_id:12345\r\nipb_pass_hash: fixture-hash\r\nigneous: fixture-igneous',
    'Cookie: ipb_member_id=12345; ipb_pass_hash=fixture-hash; igneous=fixture-igneous',
    '{"ipb_member_id":12345,"ipb_pass_hash":"fixture-hash","igneous":"fixture-igneous"}',
    '{"cookies":{"ipb_member_id":"12345","ipb_pass_hash":"fixture-hash","igneous":"fixture-igneous"}}',
    '[{"name":"ipb_member_id","value":"12345"},{"name":"ipb_pass_hash","value":"fixture-hash"},{"name":"igneous","value":"fixture-igneous"}]',
    "{'ipb_member_id': '12345', 'ipb_pass_hash': 'fixture-hash', 'igneous': 'fixture-igneous'}",
  ]) {
    test('recognizes common cookie representation ${input.substring(0, 18)}',
        () {
      expect(parseCookieInput(input), {
        'ipb_member_id': '12345',
        'ipb_pass_hash': 'fixture-hash',
        'igneous': 'fixture-igneous',
      });
    });
  }

  test('values preserve equals, colons, base64 padding and URL encoding', () {
    expect(
        parseCookieInput('access_token=abc:def==; refresh_token=foo%2Bbar%3D'),
        {
          'access_token': 'abc:def==',
          'refresh_token': 'foo%2Bbar%3D',
        });
    expect(parseCookieInput('"access_token": "abc:def=="'),
        {'access_token': 'abc:def=='});
  });

  test('JSON escaping is decoded by the JSON parser', () {
    expect(parseCookieInput(r'{"access_token":"abc\u003d\u003d"}'),
        {'access_token': 'abc=='});
    expect(parseCookieInput(jsonEncode('access_token=abc==')),
        {'access_token': 'abc=='});
  });

  test('cookie metadata and attributes are excluded', () {
    expect(
        parseCookieInput(
            'Set-Cookie: access_token=fixture; Path=/; Domain=.nhentai.net; HttpOnly; Secure; SameSite=Lax\n'
            'Set-Cookie: refresh_token=fixture-refresh; Expires=Wed, 21 Oct 2037 07:28:00 GMT; Path=/'),
        {
          'access_token': 'fixture',
          'refresh_token': 'fixture-refresh',
        });
    expect(
        parseCookieInput(
            'access_token=fixture; Path=/; Domain=.nhentai.net; Max-Age=3600'),
        {
          'access_token': 'fixture',
        });
  });

  test('browser JSON wrappers preserve only name/value and matching domains',
      () {
    final input = jsonEncode({
      'cookies': [
        {
          'name': 'access_token',
          'value': 'fixture',
          'domain': '.nhentai.net',
          'path': '/',
          'secure': true,
          'httpOnly': true,
          'expirationDate': 9999999999
        },
        {
          'name': 'access_token',
          'value': 'wrong-site',
          'domain': '.example.test'
        },
        {'name': 'refresh_token', 'value': 'fixture-refresh'},
      ]
    });
    expect(parseCookieInput(input, domains: {'nhentai.net'}), {
      'access_token': 'fixture',
      'refresh_token': 'fixture-refresh',
    });
  });

  test('JSON header exports parse their Cookie value', () {
    expect(
        parseCookieInput(jsonEncode({
          'headers': {'Cookie': 'a=fixture; b=other'}
        })),
        {'a': 'fixture', 'b': 'other'});
    expect(
        parseCookieInput(jsonEncode([
          {'name': 'Cookie', 'value': 'a=fixture; b=other'}
        ])),
        {'a': 'fixture', 'b': 'other'});
  });

  test('quoted text, CRLF, BOM and duplicate assignments are handled', () {
    expect(
        parseCookieInput(
            '\ufeff  ipb_member_id = "12345"; ipb_pass_hash: \'fixture==\'\r\n'
            'ipb_member_id=67890'),
        {'ipb_member_id': '67890', 'ipb_pass_hash': 'fixture=='});
  });

  test('invalid values cannot become cookies', () {
    expect(
        parseCookieInput(jsonEncode({
          'access_token': null,
          'refresh_token': false,
          'api_key': '',
          'a\r\nb': 'fixture',
          'sessionid': 'fixture\r\nInjected: value',
        })),
        isEmpty);
    expect(parseCookieInput('not cookie text'), isEmpty);
    expect(parseCookieInput(''), isEmpty);
  });

  test('field names are extracted with boundaries', () {
    expect(parseCookieInput('not_ipb_member_id=123; ipb_member_id=456'), {
      'not_ipb_member_id': '123',
      'ipb_member_id': '456',
    });
  });
}
