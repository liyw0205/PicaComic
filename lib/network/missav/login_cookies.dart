import 'dart:convert';

import 'package:pica_comic/network/cookie_input.dart';

Map<String, String> parseMissAvCookieInput(String input) =>
    parseCookieInput(input, domains: {'missav.ai'});

bool? missAvResponseAuthentication(String body) {
  try {
    final value = jsonDecode(body);
    if (value is! Map || !value.containsKey('user')) return null;
    final user = value['user'];
    if (user == null) return false;
    return user is Map ? true : null;
  } on FormatException {
    return null;
  }
}
