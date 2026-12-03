import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/data_maintenance.dart';
import 'package:pica_comic/foundation/local_library/file_access.dart';
import 'package:pica_comic/foundation/local_library/index.dart';
import 'package:pica_comic/foundation/local_library/location.dart';
import 'package:pica_comic/foundation/local_library/scan.dart';
import 'package:pica_comic/foundation/local_library/scan_task.dart';

class _Access implements LocalDirectoryAccess {
  final ready = Completer<void>(), release = Completer<void>();
  int closed = 0, reads = 0;
  bool fail = false;
  @override
  Stream<LocalDirectoryEntry> list(String directory) async* {
    reads++;
    ready.complete();
    await release.future;
    if (fail) throw const FileSystemException('fixture');
    yield LocalDirectoryEntry('$directory/1.jpg', '1.jpg', isDirectory: false);
  }

  Future<void> close() async => closed++;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temp;
  late LocalLibraryIndex index;
  late LocalLibraryLocation location;
  setUp(() async {
    temp = await Directory.systemTemp.createTemp('local-scan-task-');
    index = LocalLibraryIndex('${temp.path}/index.db');
    location = LocalLibraryLocation.file('${temp.path}/Book', 'Book');
  });
  tearDown(() async {
    await DataMaintenance.waitForIdle();
    index.close();
    await temp.delete(recursive: true);
  });
  LocalLibraryScanTask task(_Access access) => LocalLibraryScanTask(
      index: index,
      location: location,
      access: access,
      mode: LocalScanMode.book,
      closeAccess: access.close);

  test(
      'real file scan previews before commit and rescans without changing page ID',
      () async {
    await Directory(location.root.reference).create();
    await File('${location.root.reference}/1.jpg').writeAsString('fixture');
    LocalLibraryScanTask create() => LocalLibraryScanTask(
        index: index,
        location: location,
        access: LocalFileDirectoryAccess(),
        mode: LocalScanMode.book);
    final first = create();
    final preview = await first.scan();
    expect(preview.single.pageCount, 1);
    expect(index.roots, isEmpty);
    expect(await first.commit(), isTrue);
    final before = index.books(index.roots.single.id).single;
    final next = create();
    await next.scan();
    expect(index.book(before.id)!.toJson(), before.toJson());
    expect(await next.commit(), isTrue);
    expect(index.book(before.id)!.toJson(), before.toJson());
    expect(await next.commit(), isFalse);
  });

  test('cancel before scan closes adapter without enumerating or writing',
      () async {
    final access = _Access(), operation = task(_Access());
    final selected = task(access);
    await selected.cancel();
    await expectLater(selected.scan(), throwsA(isA<LocalScanCancelled>()));
    expect(access.closed, 1);
    expect(access.reads, 0);
    expect(index.roots, isEmpty);
    expect(() => operation.commit(), throwsStateError);
  });

  test('cancel during scan retains prior index and discards late response',
      () async {
    final initial = _Access()..release.complete();
    final first = task(initial);
    await first.scan();
    await first.commit();
    final before = index.books(index.roots.single.id).single.toJson();
    final access = _Access(), operation = task(access);
    final scanning = operation.scan();
    await access.ready.future;
    await operation.cancel();
    expect(access.closed, 1);
    final assertion = expectLater(scanning, throwsA(isA<LocalScanCancelled>()));
    access.release.complete();
    await assertion;
    expect(index.books(index.roots.single.id).single.toJson(), before);
  });

  test('cancel after preview prevents commit even behind maintenance',
      () async {
    final access = _Access()..release.complete();
    final operation = task(access);
    await operation.scan();
    final ready = Completer<void>(), release = Completer<void>();
    final maintenance = DataMaintenance.run(() async {
      ready.complete();
      await release.future;
    });
    await ready.future;
    final committing = operation.commit();
    await operation.cancel();
    release.complete();
    await maintenance;
    expect(await committing, isFalse);
    expect(index.roots, isEmpty);
    expect(access.closed, 1);
  });

  test('new scan for same root invalidates old preview without touching disk',
      () async {
    final firstAccess = _Access()..release.complete();
    final first = task(firstAccess);
    await first.scan();
    final secondAccess = _Access()..release.complete();
    final second = task(secondAccess);
    await second.scan();
    expect(first.current, isFalse);
    expect(await first.commit(), isFalse);
    expect(index.roots, isEmpty);
    expect(await second.commit(), isTrue);
  });

  test('failed scan closes access once and never creates a registration',
      () async {
    final access = _Access()
      ..fail = true
      ..release.complete();
    final operation = task(access);
    await expectLater(operation.scan(), throwsA(isA<FileSystemException>()));
    expect(index.roots, isEmpty);
    expect(access.closed, 1);
    await operation.cancel();
    expect(access.closed, 1);
    expect(() => operation.commit(), throwsStateError);
    await expectLater(operation.scan(), throwsStateError);
  });

  test(
      'preview cannot commit before access cleanup finishes or when cleanup fails',
      () async {
    final access = _Access()..release.complete();
    final ready = Completer<void>(), finish = Completer<void>();
    final operation = LocalLibraryScanTask(
        index: index,
        location: location,
        access: access,
        mode: LocalScanMode.book,
        closeAccess: () async {
          ready.complete();
          await finish.future;
        });
    final scanning = operation.scan();
    await ready.future;
    expect(() => operation.commit(), throwsStateError);
    final assertion = expectLater(scanning, throwsStateError);
    finish.completeError(StateError('fixture cleanup'));
    await assertion;
    expect(() => operation.commit(), throwsStateError);
    expect(index.roots, isEmpty);
  });
}
