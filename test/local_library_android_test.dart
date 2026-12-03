import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/local_library/android_access.dart';
import 'package:pica_comic/foundation/local_library/scan.dart';

const _tree = 'content://fixture/tree/root';
const _root = 'content://fixture/tree/root/document/root';
const _page = 'content://fixture/tree/root/document/page%3A1';
const _channel = MethodChannel('pica_comic/local_library');

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  late List<MethodCall> calls;
  late Future<Object?> Function(MethodCall) handle;
  setUp(() {
    calls = [];
    handle = (_) async => null;
    binding.defaultBinaryMessenger.setMockMethodCallHandler(_channel, (call) {
      calls.add(call);
      return handle(call);
    });
  });
  tearDown(() =>
      binding.defaultBinaryMessenger.setMockMethodCallHandler(_channel, null));

  AndroidLocalDirectoryAccess access() => AndroidLocalDirectoryAccess(
      _tree, const LocalDirectoryEntry(_root, 'Book', isDirectory: true));

  test(
      'directory selection preserves tree and document URI with no path conversion',
      () async {
    handle = (_) async => {'tree': _tree, 'reference': _root, 'name': 'Book'};
    final selected = (await AndroidLocalDirectoryAccess.pick())!;
    expect(selected.tree, _tree);
    expect(selected.root.reference, _root);
    expect(selected.root.isDirectory, isTrue);
    expect(calls.single.method, 'pickDirectory');
    await selected.close();
  });

  test('canceling directory picker creates no access session', () async {
    expect(await AndroidLocalDirectoryAccess.pick(), isNull);
    expect(calls.map((call) => call.method), ['pickDirectory']);
  });

  test('document enumeration passes granted tree and unique request identity',
      () async {
    handle = (call) async {
      expect(call.arguments['tree'], _tree);
      expect(call.arguments['reference'], _root);
      return [
        {'reference': _page, 'name': '1.jpg', 'isDirectory': false}
      ];
    };
    final selected = access();
    final result = await LocalLibraryScanner(selected)
        .scan(selected.root, mode: LocalScanMode.book);
    expect(result.single.chapters.single.pages.single.reference, _page);
    await selected.list(_root).toList();
    expect(
        calls.map((call) => call.method), ['listDirectory', 'listDirectory']);
    expect(calls.map((call) => call.arguments['requestId']).toSet().length, 2);
    await selected.close();
  });

  test('page reading transports bytes and enforces the limit on both sides',
      () async {
    handle = (call) async {
      expect(call.method, 'readPage');
      expect(call.arguments['reference'], _page);
      expect(call.arguments['tree'], _tree);
      expect(call.arguments['maxBytes'], 4);
      return Uint8List.fromList([1, 2, 3]);
    };
    final selected = access();
    expect(await selected.readPage(_page, maxBytes: 4), [1, 2, 3]);
    handle = (_) async => Uint8List.fromList([1, 2, 3, 4, 5]);
    await expectLater(
        selected.readPage(_page, maxBytes: 4), throwsFormatException);
    handle = (_) async => Uint8List(0);
    await expectLater(selected.readPage(_page), throwsFormatException);
    final count = calls.length;
    await expectLater(
        selected.readPage(_page, maxBytes: 0), throwsArgumentError);
    await expectLater(selected.readPage(_page, maxBytes: 64 * 1024 * 1024 + 1),
        throwsArgumentError);
    expect(calls.length, count);
    await selected.close();
  });

  test('closing cancels in-flight enumeration and discards its late result',
      () async {
    final response = Completer<Object?>(), ready = Completer<void>();
    handle = (call) async {
      if (call.method == 'cancel') return null;
      ready.complete();
      return response.future;
    };
    final selected = access();
    final pending = selected.list(_root).toList();
    await ready.future;
    await selected.close();
    await selected.close();
    expect(calls.map((call) => call.method), ['listDirectory', 'cancel']);
    expect(
        calls.last.arguments['requestId'], calls.first.arguments['requestId']);
    final assertion = expectLater(pending, throwsA(isA<LocalScanCancelled>()));
    response.complete([
      {'reference': _page, 'name': '1.jpg', 'isDirectory': false}
    ]);
    await assertion;
    await expectLater(
        selected.readPage(_page), throwsA(isA<LocalScanCancelled>()));
    expect(calls.length, 2);
  });

  test(
      'lost authorization remains an explicit platform error and can be retried',
      () async {
    final selected = access();
    handle = (_) async => throw PlatformException(code: 'permission_lost');
    await expectLater(
        selected.list(_root).toList(),
        throwsA(isA<PlatformException>()
            .having((error) => error.code, 'code', 'permission_lost')));
    handle = (_) async => [];
    expect(await selected.list(_root).toList(), isEmpty);
    expect(calls.length, 2);
    await selected.close();
  });

  for (final response in [
    <String, Object>{},
    {'tree': _tree, 'reference': '/storage/book', 'name': 'Book'},
    {'tree': 'file:///book', 'reference': _root, 'name': 'Book'},
    {'tree': _tree, 'reference': _root, 'name': ''}
  ]) {
    test('invalid picker response cannot create an access session $response',
        () async {
      handle = (_) async => response;
      await expectLater(
          AndroidLocalDirectoryAccess.pick(), throwsFormatException);
    });
  }

  for (final response in [
    null,
    [null],
    [
      {'reference': _page, 'name': '1.jpg', 'isDirectory': 'false'}
    ],
    [
      {'reference': '/storage/1.jpg', 'name': '1.jpg', 'isDirectory': false}
    ],
    [
      {
        'reference': 'content://other/tree/root/document/page',
        'name': '1.jpg',
        'isDirectory': false
      }
    ],
    [
      {
        'reference': 'content://fixture/tree/another/document/page',
        'name': '1.jpg',
        'isDirectory': false
      }
    ]
  ]) {
    test('invalid directory payload rejects the entire scan $response',
        () async {
      handle = (_) async => response;
      final selected = access();
      await expectLater(
          LocalLibraryScanner(selected)
              .scan(selected.root, mode: LocalScanMode.book),
          throwsFormatException);
      await selected.close();
    });
  }

  test('foreign or malformed page reference never reaches native reader',
      () async {
    final selected = access();
    for (final reference in [
      'file:///book/1.jpg',
      'content://other/tree/root/document/page',
      'content://fixture/tree/another/document/page',
      'content://fixture/tree/root/document/page?extra=1',
      'content://fixture/tree/root',
    ]) {
      await expectLater(selected.readPage(reference), throwsFormatException);
    }
    expect(calls, isEmpty);
    await selected.close();
  });

  test(
      'closing an in-flight read treats provider close failure as cancellation',
      () async {
    final ready = Completer<void>(), response = Completer<Object?>();
    handle = (call) async {
      if (call.method == 'cancel') return null;
      ready.complete();
      return response.future;
    };
    final selected = access();
    final loading = selected.readPage(_page);
    await ready.future;
    await selected.close();
    final assertion = expectLater(loading, throwsA(isA<LocalScanCancelled>()));
    response.completeError(PlatformException(code: 'directory_io'));
    await assertion;
  });
}
