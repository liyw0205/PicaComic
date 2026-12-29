import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/network/source_network_policy.dart';
import 'package:pica_comic/network/source_request_telemetry.dart';
import 'package:pica_comic/tools/source_health_checker.dart';

void main() {
  test('counts categories, transports, outcomes and combined keys', () {
    final telemetry = SourceRequestTelemetry();
    telemetry.record(
      category: SourceRequestCategory.list,
      transport: SourceRequestTransport.dio,
      outcome: SourceRequestOutcome.success,
      duration: const Duration(milliseconds: 50),
    );
    telemetry.record(
      category: SourceRequestCategory.detail,
      transport: SourceRequestTransport.headless,
      outcome: SourceRequestOutcome.challenge,
      duration: const Duration(milliseconds: 400),
      count: 2,
    );
    expect(telemetry.total, 3);
    expect(telemetry.byTransport['dio'], 1);
    expect(telemetry.byTransport['headless'], 2);
    expect(telemetry.byCategory['list'], 1);
    expect(telemetry.byCategory['detail'], 2);
    expect(telemetry.byOutcome['challenge'], 2);
    expect(telemetry.byCategoryTransport['detail|headless'], 2);
    expect(
        telemetry.byCategoryTransportOutcome['detail|headless|challenge'], 2);
  });

  test('duration buckets use fixed six boundaries', () {
    final telemetry = SourceRequestTelemetry();
    for (final ms in [0, 99, 100, 299, 300, 999, 1000, 2999, 3000, 9999, 10000, -5]) {
      telemetry.record(
        category: SourceRequestCategory.api,
        transport: SourceRequestTransport.dio,
        outcome: SourceRequestOutcome.success,
        duration: Duration(milliseconds: ms),
      );
    }
    expect(sourceRequestDurationBucket(99), 0);
    expect(sourceRequestDurationBucket(100), 1);
    expect(sourceRequestDurationBucket(299), 1);
    expect(sourceRequestDurationBucket(300), 2);
    expect(sourceRequestDurationBucket(999), 2);
    expect(sourceRequestDurationBucket(1000), 3);
    expect(sourceRequestDurationBucket(2999), 3);
    expect(sourceRequestDurationBucket(3000), 4);
    expect(sourceRequestDurationBucket(9999), 4);
    expect(sourceRequestDurationBucket(10000), 5);
    expect(telemetry.durationBucketsMs['api|dio'], [3, 2, 2, 2, 2, 1]);
  });

  test('retry histogram saturates at 5+ and reset clears everything', () {
    final telemetry = SourceRequestTelemetry();
    for (final retries in [0, 0, 1, 2, 3, 4, 5, 9, -1]) {
      telemetry.record(
        category: SourceRequestCategory.play,
        transport: SourceRequestTransport.dio,
        outcome: SourceRequestOutcome.success,
        duration: Duration.zero,
        retries: retries,
      );
    }
    expect(telemetry.retryHistogram, [3, 1, 1, 1, 1, 2]);
    telemetry.reset();
    expect(telemetry.total, 0);
    expect(telemetry.retryHistogram.reduce((a, b) => a + b), 0);
    expect(telemetry.fallbackChains, isEmpty);
  });

  test('fallback chains are bounded to 4 hops and 32 labels including overflow',
      () {
    final telemetry = SourceRequestTelemetry();
    telemetry.record(
      category: SourceRequestCategory.list,
      transport: SourceRequestTransport.bridge,
      outcome: SourceRequestOutcome.success,
      duration: Duration.zero,
      fallbackChain: [
        SourceRequestTransport.dio,
        SourceRequestTransport.webview,
        SourceRequestTransport.headless,
        SourceRequestTransport.bridge,
        SourceRequestTransport.native,
      ],
    );
    expect(telemetry.fallbackChains.keys.single, 'dio>webview>headless>bridge');
    expect(telemetry.fallbackOutcomes['dio>webview>headless>bridge|success'], 1);

    final enums = SourceRequestTransport.values;
    for (var i = 0; i < 60; i++) {
      telemetry.record(
        category: SourceRequestCategory.api,
        transport: enums[i % enums.length],
        outcome: SourceRequestOutcome.network,
        duration: Duration.zero,
        fallbackChain: [
          enums[(i ~/ enums.length) % enums.length],
          enums[(i ~/ (enums.length * enums.length)) % enums.length],
        ],
      );
    }
    expect(telemetry.fallbackChains.length, 32);
    expect(telemetry.fallbackChains.length, lessThanOrEqualTo(32));
    expect(telemetry.fallbackChains.containsKey('overflow'), isTrue);
    expect(
      telemetry.fallbackOutcomes.values.reduce((a, b) => a + b),
      telemetry.total,
    );
  });

  test('category inference never retains request path', () {
    expect(inferSourceRequestCategory('GET', '/'), SourceRequestCategory.list);
    expect(inferSourceRequestCategory('GET', '/search/foo'),
        SourceRequestCategory.list);
    expect(inferSourceRequestCategory('GET', '/watch?v=1'),
        SourceRequestCategory.detail);
    expect(inferSourceRequestCategory('POST', '/save'),
        SourceRequestCategory.loginWrite);
    expect(inferSourceRequestCategory('GET', '/hls/index.m3u8'),
        SourceRequestCategory.play);
    expect(inferSourceRequestCategory('GET', '/download/1'),
        SourceRequestCategory.download);
    expect(inferSourceRequestCategory('GET', '/api/videos'),
        SourceRequestCategory.api);
  });

  test('policy isolation, disable switch and malformed keys never throw', () {
    final policy = SourceNetworkPolicy();
    policy.recordRequest(
      sourceKey: '  ',
      category: SourceRequestCategory.list,
      transport: SourceRequestTransport.dio,
      outcome: SourceRequestOutcome.success,
      duration: Duration.zero,
    );
    policy.recordRequest(
      sourceKey: 'source.test',
      category: SourceRequestCategory.list,
      transport: SourceRequestTransport.dio,
      outcome: SourceRequestOutcome.success,
      duration: const Duration(milliseconds: 250),
    );
    Map<String, Object?> totalOf(String key) {
      final bucket = policy.diagnosticSummary()[key] as Map<String, Object?>;
      final telemetry = bucket['requestTelemetry'] as Map<String, Object?>;
      return {'total': telemetry['total']!};
    }
    expect(totalOf('unknown')['total'], 1);
    expect(totalOf('source.test')['total'], 1);

    policy.telemetryEnabled = false;
    policy.recordRequest(
      sourceKey: 'source.test',
      category: SourceRequestCategory.list,
      transport: SourceRequestTransport.dio,
      outcome: SourceRequestOutcome.success,
      duration: Duration.zero,
    );
    expect(totalOf('source.test')['total'], 1);
    policy.telemetryEnabled = true;
    expect(policy.outcomeForStatus(401), SourceRequestOutcome.loginExpired);
    expect(policy.outcomeForStatus(403), SourceRequestOutcome.challenge);
    expect(policy.outcomeForStatus(408), SourceRequestOutcome.timeout);
    expect(policy.outcomeForStatus(429), SourceRequestOutcome.rateLimited);
    expect(policy.outcomeForStatus(503), SourceRequestOutcome.httpError);
    expect(
      policy.outcomeForError(DioException(
          requestOptions: RequestOptions(path: 'https://source.test'),
          type: DioExceptionType.cancel)),
      SourceRequestOutcome.cancelled,
    );
    expect(
      policy.outcomeForError(const SocketException('offline')),
      SourceRequestOutcome.network,
    );
  });

  test('recordRequestFromOptions stores no URL, query, headers or tokens', () {
    final policy = SourceNetworkPolicy();
    final options = RequestOptions(
      path: 'https://secret.example/watch/abc?token=SUPERSECRET123',
      method: 'GET',
      headers: {
        'Authorization': 'Bearer SUPERSECRET123',
        'Cookie': 'session=SUPERSECRET123',
        'User-Agent': 'SuperSecretAgent/1.0',
      },
      extra: {
        'sourceKey': 'hanime',
        'requestFallback': ['dio', 'webview', 'headless'],
      },
    );
    policy.recordRequestFromOptions(
      options,
      transport: SourceRequestTransport.headless,
      outcome: SourceRequestOutcome.success,
      duration: const Duration(milliseconds: 700),
    );
    final bucket = policy.diagnosticSummary()['hanime'] as Map<String, Object?>;
    final summary = bucket['requestTelemetry'] as Map<String, Object?>;
    expect(summary?['total'], 1);
    expect((summary?['byCategory'] as Map)['detail'], 1);
    expect((summary?['fallbackChains'] as Map)['dio>webview>headless'], 1);
    final encoded = summary.toString();
    for (final forbidden in [
      'secret.example',
      'SUPERSECRET123',
      'session=',
      'SuperSecretAgent',
      '?',
      '/watch/abc',
    ]) {
      expect(encoded, isNot(contains(forbidden)));
    }
  });

  test('formatReport includes request telemetry without leaking secrets', () {
    final policy = SourceNetworkPolicy.instance;
    policy.reset();
    addTearDown(policy.reset);
    policy.recordRequest(
      sourceKey: 'jable',
      category: SourceRequestCategory.list,
      transport: SourceRequestTransport.dio,
      outcome: SourceRequestOutcome.challenge,
      duration: const Duration(milliseconds: 350),
    );
    final report = SourceHealthChecker.formatReport(
        [
          SourceHealthItem(
              key: 'jable',
              name: 'Jable',
              detail: 'Bearer SUPERSECRET123')
        ],
        'direct');
    expect(report, contains('请求统计'));
    expect(report, contains('"requestTelemetry"'));
    expect(report, contains('"challenge":1'));
    expect(report, isNot(contains('SUPERSECRET123')));
  });
}
