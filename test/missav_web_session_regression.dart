import 'dart:io';

import 'package:pica_comic/network/missav/web_session.dart';

void main() {
  if (!hasMissAvSessionCookies(
      [Cookie('session', 'ok')..domain = 'missav.ai'])) {
    throw StateError('Host-only account cookie was rejected');
  }
  if (hasMissAvSessionCookies([
    Cookie('cf_clearance', 'ok')..domain = '.missav.ai',
    Cookie('XSRF-TOKEN', 'ok')..domain = '.missav.ai',
  ])) {
    throw StateError('Challenge or CSRF cookie was treated as an account');
  }
  stdout.writeln('MissAV host-only session regression passed.');
}
