import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/network/nhentai_network/login_cookies.dart';

void main() {
  for (final input in [
    'access_token=fixture-access; refresh_token=fixture-refresh',
    'access_token: fixture-access\nrefresh_token: fixture-refresh',
    '{"access_token":"fixture-access","refresh_token":"fixture-refresh"}',
    '{"cookies":[{"name":"access_token","value":"fixture-access","domain":".nhentai.net"},{"name":"refresh_token","value":"fixture-refresh"}]}',
  ]) {
    test('NH accepts common cookie forms ${input.substring(0, 15)}', () {
      expect(parseNhCookieInput(input), {
        'access_token': 'fixture-access',
        'refresh_token': 'fixture-refresh'
      });
    });
  }

  test('bare API key and padded key are retained', () {
    expect(
        parseNhCookieInput('fixture-api-key'), {'api_key': 'fixture-api-key'});
    expect(parseNhCookieInput('fixture=='), {'api_key': 'fixture=='});
    expect(parseNhCookieInput('api_key=fixture=='), {'api_key': 'fixture=='});
  });

  for (final entry in {
    'Key': 'api_key',
    'Bearer': 'access_token',
    'User': 'access_token'
  }.entries) {
    test('${entry.key} Authorization works in text and JSON', () {
      for (final input in [
        'Authorization: ${entry.key} fixture-token==',
        jsonEncode({'Authorization': '${entry.key} fixture-token=='}),
        '${entry.key} fixture-token==',
      ]) {
        expect(parseNhCookieInput(input), {entry.value: 'fixture-token=='});
      }
    });
  }

  test('bad JSON and unrelated fields are not used as a bare API key', () {
    for (final input in [
      '{"access_token":',
      '{}',
      '[]',
      'foo=bar',
      '{"password":"fixture"}',
      'random words'
    ]) {
      expect(parseNhCookieInput(input), isEmpty, reason: input);
    }
  });

  test('browser export ignores tokens from unrelated sites', () {
    expect(
        parseNhCookieInput(jsonEncode([
          {
            'name': 'access_token',
            'value': 'fixture',
            'domain': '.nhentai.net'
          },
          {
            'name': 'access_token',
            'value': 'wrong-site',
            'domain': '.example.test'
          },
        ])),
        {'access_token': 'fixture'});
  });
}
