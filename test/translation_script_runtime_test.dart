import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/page_translation/script_runtime.dart';
import 'package:pica_comic/foundation/page_translation/translation_preparation.dart';

Future<String> _run(String source,
        {Future<String> Function(String)? request,
        void Function()? cancelRequests,
        Duration timeout = const Duration(seconds: 3),
        TranslationScope? scope}) =>
    TranslationScriptRuntime.run(
        source,
        const {
          'texts': ['original']
        },
        request: request ?? (_) async => '{"body":"fixture"}',
        cancelRequests: cancelRequests ?? () {},
        timeout: timeout,
        scope: scope);

void main() {
  test('isolated script awaits network and preserves result order', () async {
    final calls = <Map>[];
    var cancelled = 0;
    final result = await _run('''
      async function translate({texts}) {
        const response = await Network.sendRequest('POST', 'https://fixture.invalid/',
          {'X-Fixture':'value'}, JSON.stringify(texts));
        return {texts:[response.body]};
      }
    ''',
        request: (text) async {
          calls.add(jsonDecode(text) as Map);
          return '{"body":"translated"}';
        },
        cancelRequests: () => cancelled++);
    expect(jsonDecode(result), {
      'texts': ['translated']
    });
    expect(calls.single, {
      'method': 'http',
      'httpMethod': 'POST',
      'url': 'https://fixture.invalid/',
      'headers': {'X-Fixture': 'value'},
      'data': '["original"]',
    });
    expect(cancelled, 1);
  });

  test('runtime globals and source application bridges are isolated', () async {
    expect(
        await _run(
            'function translate() { globalThis.marker=7; return marker; }'),
        '7');
    final result = await _run('''
      function translate() {
        return [typeof marker, typeof sendMessage, typeof App, typeof fetch];
      }
    ''');
    expect(jsonDecode(result), List.filled(4, 'undefined'));
  });

  test('original microtask starvation reproducer respects caller wall deadline',
      () async {
    final runtimeError = isA<ScriptRuntimeError>()
        .having((error) => error.failure, 'failure', ScriptFailure.timeout);
    await expectLater(_run('''
      function translate() {
        const end = Date.now() + 400;
        return new Promise(resolve => {
          function next() {
            if (Date.now() < end) Promise.resolve().then(next);
            else resolve('late');
          }
          next();
        });
      }
    ''', timeout: const Duration(milliseconds: 100)), throwsA(runtimeError));
  });

  test('unending short microtasks stop without killing the native worker',
      () async {
    final result = _run('''
      function translate() {
        function next() { Promise.resolve().then(next); }
        next();
        return new Promise(() => {});
      }
    ''', timeout: const Duration(milliseconds: 150));
    await expectLater(
        result,
        throwsA(isA<ScriptRuntimeError>().having(
            (error) => error.failure, 'failure', ScriptFailure.timeout)));
    expect(await _run('function translate() { return "fresh"; }'), '"fresh"');
  });

  test('CPU loops and native memory exhaustion reject and allow later work',
      () async {
    for (final body in [
      'while (true) {}',
      'return new Uint8Array(128 * 1024 * 1024)',
    ]) {
      await expectLater(_run('function translate() { $body }'),
          throwsA(isA<ScriptRuntimeError>()));
      expect(await _run('function translate() { return 1; }'), '1');
    }
  });

  test('cancellation before admission does not start a request', () async {
    var called = 0;
    final scope = TranslationScope()..cancel();
    await expectLater(
        _run('function translate() { return 1; }', scope: scope,
            request: (_) async {
          called++;
          return '{}';
        }),
        throwsA(isA<TranslationCancelledException>()));
    expect(called, 0);
  });

  test('cancel waits for an active host promise before runtime exit', () async {
    final scope = TranslationScope();
    final active = Completer<void>(), cancelled = Completer<void>();
    final settled = Completer<String>();
    var completed = false;
    final result = _run('''
      async function translate() {
        await Network.sendRequest('GET', 'https://fixture.invalid/');
        return 'late';
      }
    ''',
            scope: scope,
            request: (_) {
              active.complete();
              return settled.future;
            },
            cancelRequests: () => cancelled.complete())
        .whenComplete(() => completed = true);
    result.ignore();
    await active.future;
    scope.cancel();
    await cancelled.future;
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(completed, isFalse);
    settled.completeError(StateError('private-host-error'));
    await expectLater(result, throwsA(isA<TranslationCancelledException>()));
  });

  test('completed script cancels and drains an unawaited request before return',
      () async {
    final cancelled = Completer<void>();
    final settled = Completer<String>();
    var completed = false;
    final result = _run('''
      function translate() {
        Network.sendRequest('GET', 'https://fixture.invalid/').catch(() => {});
        return 'done';
      }
    ''',
            request: (_) => settled.future,
            cancelRequests: () => cancelled.complete())
        .whenComplete(() => completed = true);
    await cancelled.future;
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(completed, isFalse);
    settled.complete('{}');
    expect(await result, '"done"');
  });

  test('host failures expose no source, network secrets or exception text',
      () async {
    const sensitive = 'fixture-secret-do-not-return';
    try {
      await _run('''
        async function translate() { return await Network.sendRequest('GET',
          'https://fixture.invalid/?secret=$sensitive'); }
      ''', request: (_) async => throw StateError(sensitive));
      fail('Expected script failure');
    } on ScriptRuntimeError catch (error) {
      expect(error.failure, ScriptFailure.script);
      expect(error.toString(), isNot(contains(sensitive)));
    }
  });

  test('source input and serialized output have capacity limits', () async {
    await expectLater(_run('x' * (TranslationScriptRuntime.maxSourceBytes + 1)),
        throwsA(isA<ScriptRuntimeError>()));
    await expectLater(
        TranslationScriptRuntime.run('function translate() {}',
            {'text': 'x' * (TranslationScriptRuntime.maxInputBytes + 1)},
            request: (_) async => '{}', cancelRequests: () {}),
        throwsA(isA<ScriptRuntimeError>()));
    await expectLater(
        _run('function translate() { return "x".repeat(600000); }'),
        throwsA(isA<ScriptRuntimeError>()));
    await expectLater(
        _run('function translate() { return "\\u4e2d".repeat(200000); }'),
        throwsA(isA<ScriptRuntimeError>()));
  });

  test('syntax errors and exceptions do not contaminate subsequent workers',
      () async {
    for (final source in [
      'function translate(',
      'function translate() { throw new Error("fixture-secret"); }',
      'function translate() { Promise.reject("fixture-secret"); return 1; }',
    ]) {
      try {
        await _run(source);
      } on ScriptRuntimeError catch (error) {
        expect(error.toString(), isNot(contains('fixture-secret')));
      }
      expect(await _run('function translate() { return "fresh"; }'), '"fresh"');
    }
  });

  test('network messages and unfinished calls are bounded', () async {
    var calls = 0;
    final pending = Completer<String>();
    await expectLater(
        _run('''
      async function translate() {
        await Promise.all(Array.from({length:20}, () =>
          Network.sendRequest('GET', 'https://fixture.invalid/')));
      }
    ''',
            request: (_) {
              calls++;
              return pending.future;
            },
            cancelRequests: () => pending.complete('{}')),
        throwsA(isA<ScriptRuntimeError>()));
    expect(calls, lessThanOrEqualTo(8));
    expect(calls, greaterThan(0));
    calls = 0;
    await expectLater(
        _run('''
      async function translate() { return await Network.sendRequest('POST',
        'https://fixture.invalid/', {}, 'x'.repeat(100000)); }
    ''', request: (_) async {
          calls++;
          return '{}';
        }),
        throwsA(isA<ScriptRuntimeError>()));
    expect(calls, 0);
  });
}
