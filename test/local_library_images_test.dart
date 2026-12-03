import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/local_library/android_access.dart';
import 'package:pica_comic/foundation/local_library/images.dart';
import 'package:pica_comic/foundation/local_library/index.dart';
import 'package:pica_comic/foundation/local_library/location.dart';
import 'package:pica_comic/foundation/local_library/scan.dart';

const _tree = 'content://fixture/tree/root';
const _root = 'content://fixture/tree/root/document/root';
const _page = 'content://fixture/tree/root/document/page';

class _Documents extends AndroidLocalDirectoryAccess {
  _Documents(this.read, this.release)
      : super(
            _tree, const LocalDirectoryEntry(_root, 'Book', isDirectory: true));
  final Future<Uint8List> Function() read;
  final void Function() release;
  bool closed = false;
  @override
  Future<Uint8List> readPage(String reference,
          {int maxBytes = 32 * 1024 * 1024}) =>
      read();
  @override
  Future<void> close() async {
    if (closed) return;
    closed = true;
    release();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final location = LocalLibraryLocation.document(_tree, _root, 'Book');
  final root =
      LocalLibraryRoot('root', location, LocalScanMode.book, DateTime(2026));
  const page = LocalLibraryPage('page', _page, '1.png');
  late Directory temp;
  setUp(() async =>
      temp = await Directory.systemTemp.createTemp('local-images-'));
  tearDown(() => temp.delete(recursive: true));

  test('real file reads remain offline and do not copy or delete the original',
      () async {
    final file = File('${temp.path}/1.png');
    await file.writeAsBytes([1, 2, 3]);
    final images = LocalLibraryImages(
        findCache: (_) async => fail('file must not use document cache'),
        writeCache: (_, __) async => fail('file must not be copied'));
    final fileRoot = LocalLibraryRoot(
        'file',
        LocalLibraryLocation.file(temp.path, 'Book'),
        LocalScanMode.book,
        DateTime(2026));
    final result = await images
        .load(fileRoot, LocalLibraryPage('1', file.path, '1.png'))
        .single;
    expect(result.data, [1, 2, 3]);
    images.close();
    expect(await file.readAsBytes(), [1, 2, 3]);
    expect(await temp.list().length, 1);
  });

  test('canceling one subscriber keeps the shared page read for another',
      () async {
    final ready = Completer<void>(), bytes = Completer<Uint8List>();
    int reads = 0, closed = 0, writes = 0;
    final images = LocalLibraryImages(
        findCache: (_) async => null,
        writeCache: (_, __) async => writes++,
        documentAccess: (_) => _Documents(() {
              reads++;
              ready.complete();
              return bytes.future;
            }, () => closed++));
    final first =
        images.load(root, page).listen((_) => fail('cancelled subscriber'));
    final second = images.load(root, page).single;
    await ready.future;
    await first.cancel();
    expect(closed, 0);
    bytes.complete(Uint8List.fromList([9]));
    expect((await second).data, [9]);
    expect((reads, closed, writes), (1, 1, 1));
    images.close();
  });

  test(
      'canceling final subscriber releases access and sliding back starts a fresh read',
      () async {
    final ready = Completer<void>(), old = Completer<Uint8List>();
    int reads = 0, closed = 0, writes = 0;
    final images = LocalLibraryImages(
        findCache: (_) async => null,
        writeCache: (_, __) async => writes++,
        documentAccess: (_) => _Documents(() {
              reads++;
              if (reads == 1) {
                ready.complete();
                return old.future;
              }
              return Future.value(Uint8List.fromList([2]));
            }, () => closed++));
    final subscription =
        images.load(root, page).listen((_) => fail('late page'));
    await ready.future;
    await subscription.cancel();
    expect(closed, 1);
    final replacement = images.load(root, page).single;
    expect((await replacement).data, [2]);
    old.complete(Uint8List.fromList([1]));
    await Future<void>.delayed(Duration.zero);
    expect((reads, closed, writes, images.active), (2, 2, 1, 0));
    images.close();
  });

  test(
      'bounded queue cancels waiting pages without opening them and drains after failure',
      () async {
    final ready = Completer<void>(), first = Completer<Uint8List>();
    int reads = 0;
    final images = LocalLibraryImages(
        maxActive: 1,
        maxWaiting: 1,
        findCache: (_) async => null,
        writeCache: (_, __) async {},
        documentAccess: (_) => _Documents(() {
              reads++;
              if (reads == 1) {
                ready.complete();
                return first.future;
              }
              return Future.value(Uint8List.fromList([2]));
            }, () {}));
    final pending = images.load(root, page).single;
    final failure = expectLater(pending, throwsStateError);
    await ready.future;
    final waiting = images
        .load(root, const LocalLibraryPage('2', _page, '2.png'))
        .listen((_) {});
    expect(images.waiting, 1);
    await expectLater(
        images.load(root, const LocalLibraryPage('3', _page, '3.png')).single,
        throwsA(isA<LocalLibraryBusy>()));
    await waiting.cancel();
    expect(images.waiting, 0);
    final next =
        images.load(root, const LocalLibraryPage('4', _page, '4.png')).single;
    first.completeError(StateError('fixture provider failure'));
    await failure;
    expect((await next).data, [2]);
    expect(reads, 2);
    expect((await images.load(root, page).single).data, [2]);
    images.close();
  });

  test('document cache is reused and a rescan selects a different revision',
      () async {
    final cached = File('${temp.path}/cached');
    await cached.writeAsBytes([7]);
    final keys = <String, String>{};
    int reads = 0;
    final images = LocalLibraryImages(
        findCache: (key) async => keys[key],
        writeCache: (key, _) async => keys[key] = cached.path,
        documentAccess: (_) => _Documents(() async {
              reads++;
              return Uint8List.fromList([7]);
            }, () {}));
    expect((await images.load(root, page).single).data, [7]);
    final reopened = await images.load(root, page).single;
    expect(reopened.data, isNull);
    expect(await reopened.getFile().readAsBytes(), [7]);
    expect(reads, 1);
    final changed =
        LocalLibraryRoot(root.id, location, root.mode, DateTime(2027));
    await images.load(changed, page).single;
    expect(reads, 2);
    images.close();
  });

  test('cache write failure keeps readable page and close cancels all waiters',
      () async {
    final images = LocalLibraryImages(
        findCache: (_) async => null,
        writeCache: (_, __) async => throw const FileSystemException('full'),
        documentAccess: (_) =>
            _Documents(() async => Uint8List.fromList([1]), () {}));
    expect((await images.load(root, page).single).data, [1]);
    images.close();
    await expectLater(
        images.load(root, page).single, throwsA(isA<LocalScanCancelled>()));
  });

  test('close actively cancels document reads and waiting subscriptions',
      () async {
    final ready = Completer<void>(), reading = Completer<Uint8List>();
    final images = LocalLibraryImages(
        maxActive: 1,
        findCache: (_) async => null,
        documentAccess: (_) => _Documents(() {
              ready.complete();
              return reading.future;
            }, () => reading.completeError(const LocalScanCancelled())));
    final pending = images.load(root, page).single;
    final failure = expectLater(pending, throwsA(isA<LocalScanCancelled>()));
    await ready.future;
    final waiting =
        images.load(root, const LocalLibraryPage('2', _page, '2.png')).single;
    final waitingFailure =
        expectLater(waiting, throwsA(isA<LocalScanCancelled>()));
    images.close();
    await Future.wait([failure, waitingFailure]);
    await Future<void>.delayed(Duration.zero);
    expect((images.active, images.waiting), (0, 0));
  });

  test(
      'restore cancels subscribers, waits for active reads and permits fresh reads afterwards',
      () async {
    final ready = Completer<void>(), reading = Completer<Uint8List>();
    var reads = 0, finished = false;
    final images = LocalLibraryImages(
        maxActive: 1,
        findCache: (_) async => null,
        writeCache: (_, __) async {},
        documentAccess: (_) => _Documents(() {
              reads++;
              if (reads == 1) {
                ready.complete();
                return reading.future;
              }
              return Future.value(Uint8List.fromList([3]));
            }, () {}));
    final pending = expectLater(
        images.load(root, page).single, throwsA(isA<LocalScanCancelled>()));
    await ready.future;
    final waiting = expectLater(
        images.load(root, const LocalLibraryPage('2', _page, '2.png')).single,
        throwsA(isA<LocalScanCancelled>()));
    final restore = images.beginRestore().then((_) => finished = true);
    await Future.wait([pending, waiting]);
    expect(finished, isFalse);
    await expectLater(
        images.load(root, page).single, throwsA(isA<LocalScanCancelled>()));
    reading.complete(Uint8List.fromList([1]));
    await restore;
    expect((images.active, images.waiting, reads), (0, 0, 1));
    images.finishRestore();
    expect((await images.load(root, page).single).data, [3]);
    images.close();
  });
}
