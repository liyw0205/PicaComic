import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import 'script_runtime.dart';
import 'translation_error.dart';

/// One script run owns this credential-free client and its cancellation token.
/// Requests stay at the configured provider origin and never follow redirects.
class TranslationScriptHttp {
  TranslationScriptHttp(this.origin, {Dio? client, this.beforeSend})
      : _dio = client ??
            Dio(BaseOptions(
              connectTimeout: const Duration(seconds: 15),
              receiveTimeout: const Duration(seconds: 30),
              sendTimeout: const Duration(seconds: 15),
            )) {
    if (!_validUri(origin) || origin.hasQuery) {
      throw const TranslationError('翻译脚本服务地址无效');
    }
  }

  final Uri origin;
  final FutureOr<void> Function()? beforeSend;
  final Dio _dio;
  final _cancel = CancelToken();
  final _pending = <Future<String>>{};
  bool _closed = false;
  int dispatched = 0;
  static const maxBodyBytes = 768 * 1024;

  static bool _validUri(Uri uri) =>
      uri.host.isNotEmpty &&
      uri.userInfo.isEmpty &&
      !uri.hasFragment &&
      uri.port > 0 &&
      uri.port <= 65535 &&
      (uri.scheme == 'https' ||
          (uri.scheme == 'http' &&
              ['localhost', '127.0.0.1', '::1'].contains(uri.host)));

  Future<String> request(String text) {
    if (_closed || _cancel.isCancelled) {
      return Future.error(const TranslationError('已取消翻译脚本请求'));
    }
    final result = _request(text);
    _pending.add(result);
    unawaited(result.then<void>((_) => _pending.remove(result),
        onError: (Object _) => _pending.remove(result)));
    return result;
  }

  Future<String> _request(String text) async {
    ResponseBody? body;
    Timer? deadline;
    try {
      if (utf8.encode(text).length > 64 * 1024) throw const FormatException();
      final value = jsonDecode(text);
      if (value is! Map ||
          value['method'] != 'http' ||
          value['httpMethod'] is! String ||
          value['url'] is! String ||
          value['headers'] is! Map ||
          (value['data'] != null && value['data'] is! String)) {
        throw const FormatException();
      }
      final method = (value['httpMethod'] as String).toUpperCase();
      final url = Uri.parse(value['url']);
      if (!['GET', 'POST', 'PUT', 'PATCH', 'DELETE', 'HEAD'].contains(method) ||
          !_validUri(url) ||
          url.origin != origin.origin) {
        throw const FormatException();
      }
      final headers = <String, String>{};
      if ((value['headers'] as Map).length > 32) throw const FormatException();
      for (final entry in (value['headers'] as Map).entries) {
        if (entry.key is! String || entry.value is! String) {
          throw const FormatException();
        }
        final key = (entry.key as String).toLowerCase();
        final item = entry.value as String;
        if (!RegExp(r"^[a-z0-9!#$%&'*+.^_`|~-]+$").hasMatch(key) ||
            headers.containsKey(key) ||
            key.startsWith('proxy-') ||
            [
              'host',
              'cookie',
              'cookie2',
              'connection',
              'transfer-encoding',
              'content-length',
              'expect',
              'upgrade',
              'trailer',
              'te'
            ].contains(key) ||
            item.length > 16384 ||
            RegExp(r'[\x00-\x1f\x7f]').hasMatch(item)) {
          throw const FormatException();
        }
        headers[key] = item;
      }
      if (_cancel.isCancelled) throw const FormatException();
      if (beforeSend != null) await beforeSend!();
      if (_cancel.isCancelled) throw const FormatException();
      dispatched++;
      // Dio 5.4.1 leaves its receive timer alive after stream cancellation.
      // Own a total HTTP deadline instead, including headers and response body.
      final timeout =
          _dio.options.receiveTimeout ?? const Duration(seconds: 30);
      deadline = Timer(
          timeout > Duration.zero && timeout < const Duration(seconds: 30)
              ? timeout
              : const Duration(seconds: 30),
          cancel);
      final response = await _dio.requestUri<ResponseBody>(url,
          data: value['data'],
          cancelToken: _cancel,
          options: Options(
            method: method,
            headers: headers,
            receiveTimeout: Duration.zero,
            followRedirects: false,
            validateStatus: (_) => true,
            responseType: ResponseType.stream,
          ));
      body = response.data!;
      final status = response.statusCode!;
      if ((status >= 300 && status < 400) ||
          body.contentLength > maxBodyBytes) {
        throw const FormatException();
      }
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in body.stream) {
        if (_cancel.isCancelled || bytes.length + chunk.length > maxBodyBytes) {
          throw const FormatException();
        }
        bytes.add(chunk);
      }
      if (_cancel.isCancelled) throw const FormatException();
      final result = jsonEncode({
        'status': status,
        'body': utf8.decode(bytes.takeBytes()),
        'headers': {
          for (final name in ['content-type', 'retry-after'])
            if (response.headers.value(name) case final value?) name: value,
        },
      });
      if (utf8.encode(result).length >
          TranslationScriptRuntime.maxMessageBytes) {
        throw const FormatException();
      }
      return result;
    } catch (_) {
      throw const TranslationError('翻译脚本请求失败');
    } finally {
      deadline?.cancel();
      // Stream decoding may fail before Dio consumes the entire response.
      // ignore: invalid_use_of_internal_member
      body?.close();
    }
  }

  void cancel() {
    if (!_cancel.isCancelled) _cancel.cancel();
  }

  Future<void> close() async {
    _closed = true;
    cancel();
    await Future.wait(_pending
        .map((future) => future.then<void>((_) {}, onError: (Object _) {}))
        .toList());
    _dio.close(force: true);
  }
}
