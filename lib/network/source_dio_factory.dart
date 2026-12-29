import 'package:dio/dio.dart';

import 'package:pica_comic/network/app_dio.dart';
import 'package:pica_comic/network/cloudflare.dart';
import 'package:pica_comic/network/cookie_jar.dart';

/// Immutable description of a per-source Dio client.
///
/// The factory owns only transport assembly (options, cookie jar, Cloudflare
/// interceptor and disposal). Challenge detection, parsers and user-facing
/// error text remain with each source.
class SourceDioConfig {
  const SourceDioConfig({
    required this.sourceKey,
    this.baseUrl = '',
    this.responseType = ResponseType.plain,
    this.connectTimeout = const Duration(seconds: 15),
    this.receiveTimeout = const Duration(seconds: 25),
    this.sendTimeout,
    this.validateStatus,
    this.headers = const {},
    this.extra = const {},
    this.challengeHosts = const {},
    this.enqueueChallenge = true,
    this.cookies = true,
    this.http2 = false,
  });

  final String sourceKey;
  final String baseUrl;
  final ResponseType responseType;
  final Duration? connectTimeout;
  final Duration? receiveTimeout;
  final Duration? sendTimeout;
  final bool Function(int?)? validateStatus;
  final Map<String, dynamic> headers;
  final Map<String, dynamic> extra;
  final Set<String> challengeHosts;
  final bool enqueueChallenge;
  final bool cookies;
  final bool http2;

  BaseOptions toBaseOptions() => BaseOptions(
        baseUrl: baseUrl,
        responseType: responseType,
        connectTimeout: connectTimeout,
        receiveTimeout: receiveTimeout,
        sendTimeout: sendTimeout,
        validateStatus: validateStatus,
        headers: Map<String, dynamic>.from(headers),
        extra: {
          ...extra,
          'sourceKey': sourceKey,
        },
      );
}

/// Builds source-scoped Dio clients with consistent transport assembly.
abstract final class SourceDioFactory {
  static Dio create(SourceDioConfig config) {
    final dio = logDio(config.toBaseOptions(), config.http2);
    if (config.cookies) {
      final jar = SingleInstanceCookieJar.instance;
      if (jar != null) dio.interceptors.add(CookieManagerSql(jar));
    }
    if (config.challengeHosts.isNotEmpty) {
      dio.interceptors.add(CloudflareInterceptor(
        challengeHosts: config.challengeHosts,
        enqueueChallenge: config.enqueueChallenge,
      ));
    }
    return dio;
  }

  /// Builds a Dio client from an existing [BaseOptions] for sources whose
  /// options are assembled dynamically (e.g. MissAV's per-request referer).
  static Dio fromOptions(
    BaseOptions options, {
    required String sourceKey,
    Set<String> challengeHosts = const {},
    bool enqueueChallenge = true,
    bool cookies = true,
    bool http2 = false,
  }) =>
      create(SourceDioConfig(
        sourceKey: sourceKey,
        baseUrl: options.baseUrl.isEmpty ? '' : options.baseUrl,
        responseType: options.responseType,
        connectTimeout: options.connectTimeout,
        receiveTimeout: options.receiveTimeout,
        sendTimeout: options.sendTimeout,
        validateStatus: options.validateStatus,
        headers: options.headers,
        extra: options.extra,
        challengeHosts: challengeHosts,
        enqueueChallenge: enqueueChallenge,
        cookies: cookies,
        http2: http2,
      ));
}
