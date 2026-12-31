import 'package:dio/dio.dart';
import 'package:pica_comic/network/cloudflare.dart';
import 'package:pica_comic/network/source_network_policy.dart';
import 'package:pica_comic/network/source_request_coordinator.dart';
import 'package:pica_comic/network/video_download_http.dart';

/// Actionable user-facing result for a source failure.
class SourceFailurePresentation {
  const SourceFailurePresentation({
    required this.message,
    required this.action,
    this.fallbackExhausted = false,
    this.overrideDetail = false,
  });

  final String message;
  final SourceFailureAction action;
  final bool fallbackExhausted;

  /// Whether the caller's raw error text should be replaced by [message]
  /// (e.g. HTTP 451 region restriction advice) instead of shown verbatim.
  final bool overrideDetail;
}

enum SourceFailureAction {
  retry,
  login,
  verify,
  wait,
  offline,
  report,
  none,
}

/// Maps classified source failures to short, actionable UI states.
///
/// Source-specific messages are preserved as [detail] when they carry useful
/// context; callers decide whether to show it alongside [message].
SourceFailurePresentation describeSourceFailure(
  Object? error, {
  String? detail,
  bool fallbackExhausted = false,
}) {
  final text = detail ?? (error is String ? error : '');
  final classified = error == null || error is String
      ? null
      : SourceNetworkPolicy.instance.classify(error);
  final kind = error is SourceNetworkException
      ? error.kind
      : error is DioException
          ? classified
          : null;
  final status = error is SourceNetworkException
      ? error.statusCode
      : error is DioException
          ? error.response?.statusCode
          : null;
  final retryAfter =
      error is SourceNetworkException ? error.retryAfter : null;

  /// Preserves source-specific detail text; the `CloudflareException: <url>`
  /// marker must be appended by the caller so `NetworkError` keeps its protocol.
  String withDetail(String base) =>
      detail != null && detail.isNotEmpty && detail != base
          ? '$base（$detail）'
          : base;

  if (error is SourceRequestCancelledException ||
      classified == SourceNetworkErrorKind.cancelled) {
    return const SourceFailurePresentation(
        message: '已取消', action: SourceFailureAction.none);
  }
  if (error is SourceHeadlessBusyException) {
    return SourceFailurePresentation(
      message: withDetail('验证浏览器繁忙，请稍后重试'),
      action: SourceFailureAction.wait,
      fallbackExhausted: fallbackExhausted,
    );
  }
  if (error is CloudflareException ||
      (status == 403 && kind == SourceNetworkErrorKind.authentication) ||
      text.contains('CloudflareException:') ||
      text.contains('验证未通过')) {
    return SourceFailurePresentation(
      message: withDetail('需要通过 Cloudflare 验证，请打开详情页完成验证后重试'),
      action: SourceFailureAction.verify,
      fallbackExhausted: fallbackExhausted,
    );
  }
  if (error is VideoTransportException && error.cloudflare) {
    return SourceFailurePresentation(
      message: withDetail('播放地址需要通过 Cloudflare 验证'),
      action: SourceFailureAction.verify,
      fallbackExhausted: fallbackExhausted,
    );
  }
  if (status == 451 || text.contains('HTTP 451')) {
    return SourceFailurePresentation(
      message: '当前网络/地区被站点限制（HTTP 451），建议切换代理线路后重试',
      action: SourceFailureAction.retry,
      fallbackExhausted: fallbackExhausted,
      overrideDetail: true,
    );
  }
  if (text == 'Login expired' || text.contains('登录已过期')) {
    return SourceFailurePresentation(
      message: withDetail('登录已失效，请重新登录'),
      action: SourceFailureAction.login,
      fallbackExhausted: fallbackExhausted,
    );
  }
  if (kind == SourceNetworkErrorKind.rateLimited ||
      classified == SourceNetworkErrorKind.rateLimited ||
      status == 429 ||
      text.contains('429')) {
    final waitText = retryAfter != null
        ? '请求过于频繁，请 ${retryAfter.inSeconds} 秒后重试'
        : '请求过于频繁，请稍后重试';
    return SourceFailurePresentation(
      message: withDetail(waitText),
      action: SourceFailureAction.wait,
      fallbackExhausted: fallbackExhausted,
    );
  }
  if (kind == SourceNetworkErrorKind.circuitOpen ||
      classified == SourceNetworkErrorKind.circuitOpen ||
      text.contains('circuitOpen')) {
    return SourceFailurePresentation(
      message: '网络不稳定或源暂不可达，请稍后重试',
      action: SourceFailureAction.retry,
      fallbackExhausted: fallbackExhausted,
      overrideDetail: true,
    );
  }
  if (kind == SourceNetworkErrorKind.timeout ||
      kind == SourceNetworkErrorKind.connection ||
      kind == SourceNetworkErrorKind.tls ||
      classified == SourceNetworkErrorKind.timeout ||
      classified == SourceNetworkErrorKind.connection ||
      classified == SourceNetworkErrorKind.tls ||
      text.contains('超时') ||
      text.contains('Timeout')) {
    return SourceFailurePresentation(
      message: withDetail('网络不稳定或源暂不可达，请稍后重试'),
      action: SourceFailureAction.retry,
      fallbackExhausted: fallbackExhausted,
    );
  }
  if (kind == SourceNetworkErrorKind.parse ||
      classified == SourceNetworkErrorKind.parse ||
      error is FormatException ||
      text.contains('解析失败')) {
    return SourceFailurePresentation(
      message: withDetail('内容解析失败，请刷新重试'),
      action: SourceFailureAction.retry,
      fallbackExhausted: fallbackExhausted,
    );
  }
  if (kind == SourceNetworkErrorKind.responseTooLarge ||
      classified == SourceNetworkErrorKind.responseTooLarge) {
    return SourceFailurePresentation(
      message: withDetail('响应内容超出限制，请重试或稍后再试'),
      action: SourceFailureAction.retry,
      fallbackExhausted: fallbackExhausted,
    );
  }
  if (kind == SourceNetworkErrorKind.server ||
      classified == SourceNetworkErrorKind.server ||
      (status ?? 0) >= 500) {
    return SourceFailurePresentation(
      message: withDetail('源服务器异常，请稍后重试'),
      action: SourceFailureAction.retry,
      fallbackExhausted: fallbackExhausted,
    );
  }
  if (text.contains('漫画源已关闭或已变更') || text.contains('站点会话正在重置')) {
    return SourceFailurePresentation(
        message: text, action: SourceFailureAction.none);
  }
  final exhausted = fallbackExhausted ||
      text.contains('fallbackExhausted') ||
      text.contains('备用加载方式也未成功');
  if (exhausted) {
    return SourceFailurePresentation(
      message: withDetail('备用加载方式也未成功，请稍后重试'),
      action: SourceFailureAction.retry,
      fallbackExhausted: true,
    );
  }
  return SourceFailurePresentation(
    message: withDetail('加载失败，请重试'),
    action: SourceFailureAction.retry,
    fallbackExhausted: false,
  );
}
