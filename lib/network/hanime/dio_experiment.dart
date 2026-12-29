import 'package:pica_comic/network/source_request_telemetry.dart';

/// Toggle for Hanime's read-only Dio-first experiment.
///
/// Default is off. It lives in implicit data so it never syncs across devices
/// and can be turned back off at any time.
const hanimeDioExperimentSettingIndex = 3;

/// Pure transport-selection logic for the Hanime experiment.
///
/// Only ordinary list/detail reads participate. Login, writes, subscriptions,
/// playback and downloads always stay on the established browser path.
abstract final class HanimeDioExperiment {
  static bool enabled(List<String> implicitData) =>
      implicitData.length > hanimeDioExperimentSettingIndex &&
      implicitData[hanimeDioExperimentSettingIndex] == '1';

  static void setEnabled(List<String> implicitData, bool value) {
    while (implicitData.length <= hanimeDioExperimentSettingIndex) {
      implicitData.add('0');
    }
    implicitData[hanimeDioExperimentSettingIndex] = value ? '1' : '0';
  }

  /// Returns whether a Dio-first attempt should be made for a read-only URI.
  static bool shouldTryDio({
    required bool enabled,
    required bool browserAvailable,
    required String method,
    required String path,
  }) {
    if (!enabled || !browserAvailable) return false;
    if (method.toUpperCase() != 'GET') return false;
    final lower = path.toLowerCase();
    // Login, account writes, CSRF and subscription endpoints never participate.
    const blockedSegments = [
      '/login',
      '/logout',
      '/register',
      '/save',
      '/subscribe',
      '/favorite',
      '/user/',
      '/auth/',
      '/csrf',
    ];
    for (final segment in blockedSegments) {
      if (lower.contains(segment)) return false;
    }
    return true;
  }

  static SourceRequestOutcome outcomeForFallback(String? message) {
    final text = message ?? '';
    if (text.contains('Cloudflare')) return SourceRequestOutcome.challenge;
    if (text == 'Login expired') return SourceRequestOutcome.loginExpired;
    if (text.contains('超时') || text.contains('Timeout')) {
      return SourceRequestOutcome.timeout;
    }
    if (text.contains('Cancelled')) return SourceRequestOutcome.cancelled;
    return SourceRequestOutcome.network;
  }

  static String reasonForRes(String? message) {
    final text = message ?? '';
    if (text.contains('Cloudflare')) return 'challenge';
    if (text == 'Login expired') return 'loginExpired';
    if (text.contains('页面数据异常') || text.contains('解析')) return 'parse';
    if (text.contains('跳转异常')) return 'redirect';
    if (text.contains('超时') || text.contains('Timeout')) return 'timeout';
    return 'network';
  }
}
