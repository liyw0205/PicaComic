import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/network/cloudflare.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/network/source_error_message.dart';
import 'package:pica_comic/network/source_network_policy.dart';
import 'package:pica_comic/network/source_request_coordinator.dart';
import 'package:pica_comic/network/video_download_http.dart';

void main() {
  test('singleFlight coalesces identical session requests but not other sessions',
      () async {
    final coordinator = SourceRequestCoordinator();
    var calls = 0;
    final completer = Completer<String>();
    SourceRequestKey key(int revision) => SourceRequestKey(
          sourceKey: 'jable',
          operation: 'page',
          requestId: '/latest-updates/',
          sessionRevision: revision,
        );
    final first = coordinator.singleFlight(key(1), () async {
      calls++;
      return completer.future;
    });
    final same = coordinator.singleFlight(key(1), () async {
      calls++;
      return 'second';
    });
    final otherSession = coordinator.singleFlight(key(2), () async {
      calls++;
      return 'other';
    });
    expect(calls, 2);
    expect(await otherSession, 'other');
    completer.complete('done');
    expect(await first, 'done');
    expect(await same, 'done');
    expect(calls, 2);
  });

  test('invalidate drops waiting requests of older sessions', () async {
    final coordinator = SourceRequestCoordinator();
    var calls = 0;
    final first = coordinator.singleFlight(
      SourceRequestKey(
          sourceKey: 'jable',
          operation: 'page',
          requestId: '/a',
          sessionRevision: 1),
      () async {
        calls++;
        return Completer<String>().future;
      },
    );
    expect(first, isA<Future<String>>());
    coordinator.invalidate(sessionRevision: 1);
    final replacement = await coordinator.singleFlight(
      SourceRequestKey(
          sourceKey: 'jable',
          operation: 'page',
          requestId: '/a',
          sessionRevision: 2),
      () async {
        calls++;
        return 'fresh';
      },
    );
    expect(replacement, 'fresh');
    expect(calls, 2);
  });

  test('headless budget serializes and respects queue cap', () async {
    final budget = SourceHeadlessBudget(maxQueued: 1);
    final gate = Completer<void>();
    final firstStarted = Completer<void>();
    final first = budget.run(1, () {
      firstStarted.complete();
      return gate.future.then((_) => 'first');
    });
    await firstStarted.future;
    var secondStarted = false;
    final second = budget.run(1, () {
      secondStarted = true;
      return Future.value('second');
    });
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(secondStarted, isFalse);
    expect(
      () => budget.run(1, () async => 'third'),
      throwsA(isA<SourceHeadlessBusyException>()),
    );
    gate.complete();
    expect(await first, 'first');
    expect(await second, 'second');
    expect(secondStarted, isTrue);
    expect(await budget.run(1, () => Future.value('after')), 'after');
  });

  test('headless budget expires queued waiters via fake clock', () async {
    var now = DateTime(2026, 12, 29, 10);
    final budget = SourceHeadlessBudget(
      maxQueued: 2,
      waitTimeout: const Duration(seconds: 5),
      now: () => now,
    );
    final gate = Completer<void>();
    final firstStarted = Completer<void>();
    final first = budget.run(1, () {
      firstStarted.complete();
      return gate.future.then((_) => 'first');
    });
    await firstStarted.future;
    final expired = budget.run(1, () => Future.value('expired'));
    await Future<void>.delayed(const Duration(milliseconds: 100));
    now = now.add(const Duration(seconds: 6));
    await expectLater(expired, throwsA(isA<SourceHeadlessBusyException>()));
    gate.complete();
    expect(await first, 'first');
    expect(await budget.run(1, () => Future.value('after')), 'after');
  });

  test('external recovery headless entries share the global budget', () async {
    final budget = SourceHeadlessBudget(maxQueued: 1);
    final gate = Completer<void>();
    final started = Completer<void>();
    final first = budget.tryRun(1, () {
      started.complete();
      return gate.future.then((_) => 'first');
    });
    await started.future;
    expect(budget.acquire(1), isFalse);
    final second = budget.tryRun(1, () async => 'second');
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(budget.acquire(1), isFalse);
    expect(
      () => budget.tryRun(1, () async => 'third'),
      returnsNormally,
    );
    gate.complete();
    expect(await first, 'first');
    expect(await second, 'second');
    expect(budget.acquire(1), isTrue);
    final queued = budget.tryRun(1, () async => 'queued');
    await Future<void>.delayed(const Duration(milliseconds: 100));
    budget.release();
    expect(await queued, 'queued');
  });

  test('nested budget runs are re-entrant instead of queueing behind themselves',
      () async {
    final budget = SourceHeadlessBudget(maxQueued: 2);
    var innerStarted = false;
    final outer = budget.run(1, () async {
      // Regression: the coordinator holds the budget while it invokes a source
      // fallback that is itself budget-guarded. Queueing there deadlocked the
      // fallback until the 30s wait expired.
      final inner = await budget.tryRun(1, () async {
        innerStarted = true;
        return 'inner';
      });
      expect(budget.isHeld, isTrue);
      return 'outer+$inner';
    });
    expect(await outer, 'outer+inner');
    expect(innerStarted, isTrue);
    expect(budget.isHeld, isFalse);
    expect(budget.isRunning, isFalse);
    // Re-entrancy must not leak into unrelated callers.
    // A separate caller is still serialized once nothing holds the budget.
    expect(await budget.run(1, () async => 'after'), 'after');
  });

  test('loadPageWithRetries fallback may reuse the budget it runs under',
      () async {
    final budget = SourceHeadlessBudget(maxQueued: 1);
    final coordinator = SourceRequestCoordinator(
      policy: SourceNetworkPolicy()
        ..configure(
          'jable',
          const SourceNetworkConfig(
            baseBackoff: Duration.zero,
            maxBackoff: Duration.zero,
          )),
      headlessBudget: budget,
      maxPageRetries: 0,
    );
    var nestedRuns = 0;
    final result = await coordinator.loadPageWithRetries<String>(
      () async => Res(null,
          errorMessage: 'CloudflareException: https://jable.tv/',
          subData: SourceRetryHint.hardChallenge),
      looksLikeAccessChallenge: (res) =>
          (res.errorMessage ?? '').contains('Cloudflare'),
      browserFallback: () async {
        final inner = await budget.run(1, () async {
          nestedRuns++;
          return const Res('<html>nested</html>');
        });
        return inner;
      },
      delay: (_) async {},
      sourceKey: 'jable',
    );
    expect(nestedRuns, 1);
    expect(result.data, '<html>nested</html>');
  });

  test('externally active headless count blocks new budget runs', () async {
    var external = 1;
    final budget = SourceHeadlessBudget(
      maxQueued: 1,
      activeHeadlessCount: () => external,
    );
    expect(await budget.tryRun(1, () async => 'blocked'), isNull);
    expect(budget.isRunning, isFalse);
    external = 0;
    expect(await budget.tryRun(1, () async => 'allowed'), 'allowed');
  });

  test('budget checks active external headless before executing', () async {
    var external = 0;
    final budget = SourceHeadlessBudget(
      activeHeadlessCount: () => external,
    );
    final result = await budget.tryRun(1, () async {
      external = 1;
      await Future<void>.delayed(const Duration(milliseconds: 10));
      return 'started';
    });
    expect(result, isNull);
    expect(external, 1);
  });

  test('loadPageWithRetries retries challenges then uses headless fallback',
      () async {
    final coordinator = SourceRequestCoordinator(
      policy: SourceNetworkPolicy()
        ..configure(
          'jable',
          const SourceNetworkConfig(
            baseBackoff: Duration.zero,
            maxBackoff: Duration.zero,
          )),
      headlessBudget: SourceHeadlessBudget(maxQueued: 1),
      maxPageRetries: 1,
    );
    var calls = 0;
    var fallbackCalls = 0;
    final result = await coordinator.loadPageWithRetries(
      () async {
        calls++;
        if (calls == 1) {
          return Res(null,
              errorMessage: 'CloudflareException: https://jable.tv/',
              subData: SourceRetryHint.hardChallenge);
        }
        return const Res.error('CloudflareException: still blocked');
      },
      looksLikeAccessChallenge: (res) =>
          (res.errorMessage ?? '').contains('Cloudflare'),
      browserFallback: () async {
        fallbackCalls++;
        return const Res('<html>ok</html>');
      },
      delay: (_) async {},
      sourceKey: 'jable',
    );
    expect(result.data, '<html>ok</html>');
    expect(calls, 3);
    expect(fallbackCalls, 1);
    final summary = coordinator.policy.diagnosticSummary()['jable']
        as Map<String, Object?>;
    final telemetry = summary['requestTelemetry'] as Map<String, Object?>;
    expect(telemetry['total'], 1);
    expect((telemetry['byTransport'] as Map)['headless'], 1);
  });

  test('earlyFallback starts the recovery browser on the first challenge',
      () async {
    final coordinator = SourceRequestCoordinator(
      policy: SourceNetworkPolicy()
        ..configure(
          'jable',
          const SourceNetworkConfig(
            baseBackoff: Duration.zero,
            maxBackoff: Duration.zero,
          )),
      headlessBudget: SourceHeadlessBudget(maxQueued: 1),
      maxPageRetries: 3,
    );
    var loadCalls = 0;
    var fallbackStarted = false;
    final gate = Completer<void>();
    final retryGate = Completer<void>();
    final fallbackFuture = coordinator.loadPageWithRetries<String>(
      () async {
        loadCalls++;
        return Res(null,
            errorMessage: 'CloudflareException: https://jable.tv/',
            subData: SourceRetryHint.hardChallenge);
      },
      looksLikeAccessChallenge: (res) =>
          (res.errorMessage ?? '').contains('Cloudflare'),
      browserFallback: () async {
        fallbackStarted = true;
        await gate.future;
        return const Res('<html>early</html>');
      },
      delay: (_) => retryGate.future,
      sourceKey: 'jable',
      earlyFallback: true,
    );
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(fallbackStarted, isTrue,
        reason: 'fallback starts after the first failed challenge attempt');
    expect(loadCalls, 1, reason: 'the backoff has not retried yet');
    retryGate.complete();
    gate.complete();
    final result = await fallbackFuture;
    expect(result.data, '<html>early</html>');
  });

  test('earlyFallback still waits for its recovered result before retrying',
      () async {
    final coordinator = SourceRequestCoordinator(
      policy: SourceNetworkPolicy()
        ..configure(
          'jable',
          const SourceNetworkConfig(
            baseBackoff: Duration.zero,
            maxBackoff: Duration.zero,
          )),
      headlessBudget: SourceHeadlessBudget(maxQueued: 1),
      maxPageRetries: 0,
    );
    final result = await coordinator.loadPageWithRetries<String>(
      () async => Res(null,
          errorMessage: 'CloudflareException: https://jable.tv/',
          subData: SourceRetryHint.hardChallenge),
      looksLikeAccessChallenge: (res) =>
          (res.errorMessage ?? '').contains('Cloudflare'),
      browserFallback: () async => const Res('<html>recovered</html>'),
      delay: (_) async {},
      sourceKey: 'jable',
      earlyFallback: true,
    );
    expect(result.data, '<html>recovered</html>');
  });

  test('describeSourceFailure maps actionable categories', () {
    expect(
      describeSourceFailure(
              SourceNetworkException(
                  kind: SourceNetworkErrorKind.authentication,
                  sourceKey: 'jable',
                  statusCode: 403,
                  message: 'fixture'),
              detail: 'CloudflareException: https://jable.tv/')
          .action,
      SourceFailureAction.verify,
    );
    expect(describeSourceFailure('Login expired').action,
        SourceFailureAction.login);
    expect(
      describeSourceFailure(
        SourceNetworkException(
            kind: SourceNetworkErrorKind.rateLimited,
            sourceKey: 'jable',
            statusCode: 429,
            retryAfter: const Duration(seconds: 5),
            message: 'fixture'),
      ).message,
      contains('5 秒'),
    );
    expect(
      describeSourceFailure(const SocketException('offline')).action,
      SourceFailureAction.retry,
    );
    expect(
      describeSourceFailure('fallback failed', fallbackExhausted: true).message,
      contains('备用加载方式'),
    );
    expect(
      describeSourceFailure(
              const VideoTransportException('blocked',
                  statusCode: 403, cloudflare: true))
          .action,
      SourceFailureAction.verify,
    );
    expect(
      describeSourceFailure(
              SourceRequestCancelledException(),
              detail: 'Cancelled')
          .action,
      SourceFailureAction.none,
    );
    expect(
      describeSourceFailure(CloudflareException('https://jable.tv/')).action,
      SourceFailureAction.verify,
    );
    expect(
      describeSourceFailure(
              const SocketException('offline'),
              detail: 'Network request failed',
              fallbackExhausted: true)
          .fallbackExhausted,
      isTrue,
    );
    expect(
      describeSourceFailure(null, detail: '漫画源已关闭或已变更').action,
      SourceFailureAction.none,
    );
    expect(
      describeSourceFailure(DioException(
        type: DioExceptionType.connectionTimeout,
        requestOptions: RequestOptions(),
      )).action,
      SourceFailureAction.retry,
    );
    final restricted = describeSourceFailure(null,
        detail: '站点返回 HTTP 451，请稍后重试');
    expect(restricted.action, SourceFailureAction.retry);
    expect(restricted.overrideDetail, isTrue);
    expect(restricted.message, contains('建议切换代理线路'));
    expect(
      describeSourceFailure('HTTP 451').message,
      contains('建议切换代理线路'),
    );
    expect(
      describeSourceFailure(DioException(
        type: DioExceptionType.badResponse,
        requestOptions: RequestOptions(),
        response: Response(
            requestOptions: RequestOptions(), statusCode: 451),
      )).message,
      contains('建议切换代理线路'),
    );
    final circuit = describeSourceFailure(null,
        detail: 'Error: SourceNetworkException(circuitOpen)');
    expect(circuit.action, SourceFailureAction.retry);
    expect(circuit.overrideDetail, isTrue);
    expect(circuit.message, contains('稍后重试'));
    expect(circuit.message, isNot(contains('circuitOpen')));
    expect(
      describeSourceFailure(
        SourceNetworkException(
          kind: SourceNetworkErrorKind.circuitOpen,
          sourceKey: 'jable',
          message: 'fixture',
        ),
      ).overrideDetail,
      isTrue,
    );
  });

  test('Res.error retains classified cause for UI presentation', () {
    const res = Res<String>.error('Network request failed',
        errorCause: SocketException('offline'));
    expect(res.failurePresentation?.action, SourceFailureAction.retry);
    expect(res.failurePresentation?.message, contains('网络不稳定'));
    const plain = Res<String>.error('加载失败');
    expect(plain.failurePresentation?.message, contains('加载失败'));
    expect(plain.failurePresentation?.action, SourceFailureAction.retry);
  });
}
