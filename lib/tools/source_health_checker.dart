import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:pica_comic/network/http_client.dart';
import 'package:pica_comic/network/network_logging.dart';
import 'package:pica_comic/network/source_network_policy.dart';

enum SourceHealthState {
  checking,
  healthy,
  challenge,
  blocked,
  httpError,
  unreachable
}

class SourceHealthItem {
  final String key;
  final String name;
  SourceHealthState state;
  int milliseconds;
  String detail;

  SourceHealthItem({
    required this.key,
    required this.name,
    this.state = SourceHealthState.checking,
    this.milliseconds = 0,
    this.detail = '',
  });

  String get stateLabel => switch (state) {
        SourceHealthState.checking => '检测中…',
        SourceHealthState.healthy => '正常',
        SourceHealthState.challenge => '需 CF 验证',
        SourceHealthState.blocked => '被拒绝/限流',
        SourceHealthState.httpError => '服务器异常',
        SourceHealthState.unreachable => '连接失败',
      };

  String toSummaryLine() =>
      '$name: $stateLabel (${milliseconds}ms)${detail.isEmpty ? '' : ' - $detail'}';
}

typedef SourceHealthProbeFn = Future<SourceHealthItem> Function(
    SourceHealthItem item);

class SourceHealthChecker {
  static const targets = <String, String>{
    'missav': 'https://missav.ai/cn/new',
    'jable': 'https://jable.tv/latest-updates/',
    'hanime': 'https://hanime1.me/',
    'iwara': 'https://api.iwara.tv/videos?limit=2&page=0',
    'rule34video': 'https://rule34video.com/',
  };

  static String displayName(String key) => switch (key) {
        'missav' => 'MissAV',
        'jable' => 'Jable',
        'hanime' => 'Hanime',
        'iwara' => 'Iwara',
        'rule34video' => 'Rule34Video',
        _ => key,
      };

  /// Runs probes concurrently and calls [onUpdate] on every state change.
  static Future<List<SourceHealthItem>> runAll({
    required Iterable<String> enabledKeys,
    SourceHealthProbeFn? probe,
    void Function(List<SourceHealthItem>)? onUpdate,
  }) async {
    final items = [
      for (final key in enabledKeys)
        if (targets.containsKey(key))
          SourceHealthItem(key: key, name: displayName(key)),
    ];
    final effectiveProbe = probe ?? _defaultProbe;
    await Future.wait(items.map((item) async {
      try {
        final result =
            await effectiveProbe(item).timeout(const Duration(seconds: 12));
        item
          ..state = result.state
          ..milliseconds = result.milliseconds
          ..detail = result.detail;
      } catch (_) {
        item
          ..state = SourceHealthState.unreachable
          ..detail = '超时或网络错误';
      }
      onUpdate?.call(List.unmodifiable(items));
    }));
    return items;
  }

  static Future<SourceHealthItem> _defaultProbe(SourceHealthItem item) async {
    final url = Uri.parse(targets[item.key]!);
    final sw = Stopwatch()..start();
    final overrides = proxyHttpOverrides;
    final client =
        (overrides ?? ProxyHttpOverrides(null)).createHttpClient(null);
    try {
      final request =
          await client.getUrl(url).timeout(const Duration(seconds: 10));
      request.headers.set('User-Agent',
          'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36');
      request.headers.set('Accept', '*/*');
      request.followRedirects = true;
      final response =
          await request.close().timeout(const Duration(seconds: 10));
      final status = response.statusCode;
      final cfMitigated = response.headers.value('cf-mitigated');
      final text = await response
          .transform(const Utf8Decoder(allowMalformed: true))
          .join()
          .timeout(const Duration(seconds: 5));
      sw.stop();
      item.milliseconds = sw.elapsedMilliseconds;
      final hasChallenge = cfMitigated == 'challenge' ||
          text.contains('window._cf_chl_opt') ||
          (status == 403 &&
              (text.contains('cf-chl-') || text.contains('Just a moment')));
      if (hasChallenge) {
        item.state = SourceHealthState.challenge;
        item.detail = 'Cloudflare 挑战，需在源页面完成验证';
      } else if (status >= 200 && status < 300) {
        if (item.key == 'iwara' || item.key == 'missav') {
          // Lightweight format sanity check so parser-breaking responses show up.
          final ok = item.key == 'iwara'
              ? text.trim().startsWith('{') || text.trim().startsWith('[')
              : text.contains('thumbnail') ||
                  text.contains('item-card') ||
                  text.contains('/api/items/');
          if (!ok) {
            item.state = SourceHealthState.httpError;
            item.detail = '页面结构异常（可能改版）';
            return item;
          }
        }
        item.state = SourceHealthState.healthy;
        item.detail = 'HTTP $status';
      } else if (status == 401 || status == 403 || status == 429) {
        item.state = SourceHealthState.blocked;
        item.detail = 'HTTP $status';
      } else {
        item.state = SourceHealthState.httpError;
        item.detail = 'HTTP $status';
      }
      return item;
    } on SocketException {
      sw.stop();
      item.milliseconds = sw.elapsedMilliseconds;
      item.state = SourceHealthState.unreachable;
      item.detail = '网络不可达/连接被拒绝';
      return item;
    } on TimeoutException {
      sw.stop();
      item.milliseconds = sw.elapsedMilliseconds;
      item.state = SourceHealthState.unreachable;
      item.detail = '请求超时';
      return item;
    } catch (error) {
      sw.stop();
      item.milliseconds = sw.elapsedMilliseconds;
      final summary = safeNetworkError(error);
      if (summary.contains('Cloudflare')) {
        item.state = SourceHealthState.challenge;
        item.detail = 'Cloudflare 验证';
      } else {
        item.state = SourceHealthState.unreachable;
        item.detail = '连接异常';
      }
      return item;
    } finally {
      client.close(force: true);
    }
  }

  static String formatReport(List<SourceHealthItem> items, String proxyDesc) {
    final buf = StringBuffer()
      ..writeln('PicaComic 源健康自检')
      ..writeln('代理: $proxyDesc')
      ..writeln('时间: ${DateTime.now().toIso8601String()}');
    for (final item in items) {
      buf.writeln(item.toSummaryLine());
    }
    buf.writeln('请求统计: ${jsonEncode(SourceNetworkPolicy.instance.diagnosticSummary())}');
    return redactLogText(buf.toString());
  }
}
