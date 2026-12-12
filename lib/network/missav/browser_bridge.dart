import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:pica_comic/foundation/log.dart';
import 'browser_scripts.dart';
import 'browser_session.dart';

int _requestId = 0;

Future<MissAvBrowserResponse> fetchMissAvInBrowser(
    InAppWebViewController controller, MissAvBrowserRequest request) async {
  final id = ++_requestId;
  var pending = true;
  Future<void> abort() async {
    try {
      await controller.evaluateJavascript(
          source: 'window.__picaMissAvRequests?.get($id)?.abort();');
    } catch (_) {}
  }

  unawaited(request.cancelToken.whenCancel.then((_) async {
    if (pending) await abort();
  }));
  final data = request.data;
  final body = data == null
      ? null
      : data is String
          ? data
          : request.form && data is Map
              ? Uri(
                  queryParameters: data
                      .map((key, value) => MapEntry('$key', '$value'))).query
              : jsonEncode(data);
  try {
    Log.info('MissAV',
        'Browser request: ${request.method} ${Uri.parse(request.url).path}');
    final result = await controller
        .callAsyncJavaScript(functionBody: missAvBrowserFetch, arguments: {
      'url': request.url,
      'method': request.method,
      'headers': {
        if (data != null)
          'Content-Type': request.form
              ? Headers.formUrlEncodedContentType
              : Headers.jsonContentType,
        ...request.headers,
      },
      'body': body,
      'requestId': id,
      'timeoutMs': request.timeout.inMilliseconds,
    }).timeout(request.timeout + const Duration(seconds: 3));
    final value = result?.value;
    if (result?.error != null ||
        value is! Map ||
        value['url'] is! String ||
        value['body'] is! String ||
        value['status'] is! int) {
      throw StateError('Invalid browser response');
    }
    Log.info('MissAV',
        'Browser response: ${request.method} ${Uri.parse(request.url).path}; HTTP ${value['status']}');
    return MissAvBrowserResponse(
        url: value['url'] as String,
        status: value['status'] as int,
        body: value['body'] as String,
        challenge: value['challenge'] == true,
        blocked: value['blocked'] == true,
        retryAfter: value['retryAfter'] as String?);
  } finally {
    pending = false;
    await abort();
  }
}
