import 'dart:convert';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';

class NhentaiLoginTokens {
  const NhentaiLoginTokens(this.accessToken, this.refreshToken);

  final String accessToken;
  final String refreshToken;

  factory NhentaiLoginTokens.fromJson(dynamic data) {
    if (data is! Map) throw const FormatException('Invalid login response');
    return NhentaiLoginTokens(
      _requiredString(data['access_token']),
      _requiredString(data['refresh_token']),
    );
  }
}

class NhentaiCaptchaConfig {
  const NhentaiCaptchaConfig(this.provider, this.siteKey);

  final String provider;
  final String siteKey;

  factory NhentaiCaptchaConfig.fromJson(dynamic data) {
    if (data is! Map) throw const FormatException('Invalid CAPTCHA config');
    return NhentaiCaptchaConfig(
      _requiredString(data['provider']),
      _requiredString(data['site_key']),
    );
  }
}

String _requiredString(dynamic value) {
  if (value is! String ||
      value.trim().isEmpty ||
      value == 'null' ||
      value == 'undefined') {
    throw const FormatException('Missing login field');
  }
  return value;
}

bool hasNhentaiPowBits(List<int> bytes, int difficulty) {
  if (difficulty < 0 || difficulty > bytes.length * 8) return false;
  for (var index = 0; index < difficulty; index++) {
    if ((bytes[index ~/ 8] & (0x80 >> (index % 8))) != 0) return false;
  }
  return true;
}

Future<String> solveNhentaiPow(String challenge, int difficulty,
    {int maxIterations = 3000000}) {
  if (difficulty < 0 || difficulty > 256 || maxIterations <= 0) {
    throw const FormatException('Invalid PoW difficulty');
  }
  if (difficulty == 0) return Future.value('');
  if (challenge.isEmpty) throw const FormatException('Missing PoW challenge');
  return Isolate.run(() {
    for (var nonce = 0; nonce < maxIterations; nonce++) {
      final text = nonce.toString();
      final bytes = sha256.convert(utf8.encode('$challenge$text')).bytes;
      if (hasNhentaiPowBits(bytes, difficulty)) return text;
    }
    throw const FormatException('PoW calculation limit exceeded');
  });
}

/// Official login protocol, based on CCBKV/PicaComic's API login flow.
/// Persistence belongs to the caller, after checking cancellation/session state.
class NhentaiLoginApi {
  const NhentaiLoginApi({required this.dio, required this.baseUrl});

  final Dio dio;
  final String baseUrl;

  Options get _options => Options(
        contentType: Headers.jsonContentType,
        responseType: ResponseType.json,
        validateStatus: (status) =>
            status != null && status >= 200 && status < 300,
        sendTimeout: const Duration(seconds: 15),
        receiveTimeout: const Duration(seconds: 15),
      );

  Future<NhentaiCaptchaConfig> getCaptchaConfig(CancelToken cancelToken) async {
    final response = await dio.get<dynamic>(
      '$baseUrl/api/v2/captcha',
      options: _options,
      cancelToken: cancelToken,
    );
    return NhentaiCaptchaConfig.fromJson(response.data);
  }

  Future<NhentaiLoginTokens> login({
    required String username,
    required String password,
    required String captchaResponse,
    required CancelToken cancelToken,
  }) async {
    if (username.trim().isEmpty ||
        password.isEmpty ||
        captchaResponse.isEmpty) {
      throw const FormatException('Missing login credentials or CAPTCHA');
    }
    final response = await dio.get<dynamic>(
      '$baseUrl/api/v2/pow',
      queryParameters: const {'action': 'login'},
      options: _options,
      cancelToken: cancelToken,
    );
    final data = response.data;
    if (data is! Map || data['difficulty'] is! int) {
      throw const FormatException('Invalid PoW challenge');
    }
    final difficulty = data['difficulty'] as int;
    final challenge = difficulty == 0 && data['challenge'] == ''
        ? ''
        : _requiredString(data['challenge']);
    final nonce = await solveNhentaiPow(challenge, difficulty);
    // Isolate work is bounded but not interruptible; never POST after a cancel.
    if (cancelToken.isCancelled) throw cancelToken.cancelError!;
    final result = await dio.post<dynamic>(
      '$baseUrl/api/v2/auth/login',
      data: {
        'username': username.trim(),
        'password': password,
        'captcha_response': captchaResponse,
        'pow_challenge': challenge,
        'pow_nonce': nonce,
      },
      options: _options,
      cancelToken: cancelToken,
    );
    return NhentaiLoginTokens.fromJson(result.data);
  }
}

String nhentaiLoginErrorText(Object error) {
  if (error is DioException) {
    if (error.type == DioExceptionType.cancel) return '登录已取消';
    final data = error.response?.data;
    final code =
        data is Map ? data['error']?.toString().toLowerCase() ?? '' : '';
    if (code.contains('captcha') || code.contains('turnstile')) {
      return '验证码无效或已过期，请重新验证';
    }
    if (code.contains('pow') || code.contains('proof')) {
      return '验证信息已过期，请重试';
    }
    return switch (error.response?.statusCode) {
      401 => '登录失败：用户名或密码错误',
      403 => '验证未通过，请重新验证',
      429 => '登录请求太频繁，请稍后再试',
      _ => '登录请求失败，请检查网络后重试',
    };
  }
  return '登录验证信息无效，请重新验证';
}
