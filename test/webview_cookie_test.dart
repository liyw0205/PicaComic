import 'package:flutter_test/flutter_test.dart';

import 'webview_cookie_regression.dart' as regression;

void main() {
  test('native WebView cookie snapshot and collector regression',
      regression.main);
}
