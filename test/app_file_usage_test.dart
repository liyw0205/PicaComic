import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/app_files.dart';

void main() {
  late Directory fixture, data;
  late AppFileLocation location;
  setUp(() async {
    fixture = await Directory.systemTemp.createTemp('pica-usage-');
    data = await Directory('${fixture.path}/data').create();
    location = AppFileLocation(AppFileRoot(AppFileArea.data, data.path));
  });
  tearDown(() => fixture.delete(recursive: true));

  test('counts logical lengths recursively without writing or reading content',
      () async {
    final file = await File('${data.path}/one').writeAsBytes([1, 2, 3]);
    final before = await file.stat();
    final folder = await Directory('${data.path}/folder').create();
    await File('${folder.path}/two').writeAsBytes([4, 5]);
    final value = await AppFileUsageTask(location).run();
    expect(value.stop, AppFileUsageStop.complete);
    expect(value.files, 2);
    expect(value.directories, 1);
    expect(value.bytes, 5);
    expect(value.scanned, 3);
    expect(value.excluded, 0);
    expect((await file.stat()).modified, before.modified);
    expect(await file.readAsBytes(), [1, 2, 3]);
  });

  test('excludes links, protected recovery trees and special nodes', () async {
    final outside = await Directory('${fixture.path}/outside').create();
    await File('${outside.path}/private').writeAsBytes(List.filled(100, 1));
    await Link('${data.path}/link').create(outside.path);
    for (final name in ['DATA-RESTORE', 'local-library-pending']) {
      await Directory('${data.path}/$name').create();
      await File('${data.path}/$name/hidden').writeAsBytes(List.filled(50, 1));
    }
    final value = await AppFileUsageTask(location).run();
    expect(value.stop, AppFileUsageStop.excluded);
    expect(value.scanned, 3);
    expect(value.bytes, 0);
    expect(value.excluded, 3);
  });

  test('entry budget is global across directories and progress is cancellable',
      () async {
    for (var i = 0; i < 130; i++) {
      await File('${data.path}/$i').writeAsBytes([1]);
    }
    final bounded = await AppFileUsageTask(location, entryLimit: 7).run();
    expect(bounded.stop, AppFileUsageStop.entryLimit);
    expect(bounded.scanned, 7);
    expect(bounded.bytes, 7);
    final task = AppFileUsageTask(location);
    var progress = 0;
    final cancelled = await task.run(onProgress: (value) {
      progress++;
      expect(value.scanned, 64);
      task.cancel();
    });
    expect(progress, 1);
    expect(cancelled.stop, AppFileUsageStop.cancelled);
    expect(cancelled.scanned, 64);
    await task.cancel();
    expect(() => task.run(), throwsStateError);
  });

  test('limits depth and does not count unvisited descendants', () async {
    await Directory('${data.path}/a/b/c').create(recursive: true);
    await File('${data.path}/a/b/c/hidden').writeAsBytes([1]);
    final value = await AppFileUsageTask(location, depthLimit: 1).run();
    expect(value.stop, AppFileUsageStop.excluded);
    expect(value.directories, 2);
    expect(value.scanned, 2);
    expect(value.bytes, 0);
  });

  test('cancel before start and time limit stop without scanning', () async {
    final task = AppFileUsageTask(location);
    await task.cancel();
    expect((await task.run()).stop, AppFileUsageStop.cancelled);
    final timed = await AppFileUsageTask(location,
            timeLimit: const Duration(microseconds: 1))
        .run();
    expect(timed.stop, AppFileUsageStop.timeLimit);
    expect(timed.scanned, 0);
  });

  test('missing or linked root fails without creation or path disclosure',
      () async {
    final missing = '${fixture.path}/missing';
    final linked = await Link('${fixture.path}/alias').create(data.path);
    for (final path in [missing, '${linked.path}/']) {
      final task = AppFileUsageTask(
          AppFileLocation(AppFileRoot(AppFileArea.cache, path)));
      await expectLater(task.run(), throwsA(isA<AppFilesException>()));
    }
    expect(await Directory(missing).exists(), isFalse);
  });

  test('ancestor replacement invalidates whole scan', () async {
    final folder = await Directory('${data.path}/folder').create();
    for (var i = 0; i < 65; i++) {
      await File('${folder.path}/$i').writeAsBytes([1]);
    }
    final outside = await Directory('${fixture.path}/outside').create();
    final task = AppFileUsageTask(location);
    await expectLater(task.run(onProgress: (_) {
      folder.renameSync('${data.path}/old');
      Link(folder.path).createSync(outside.path);
    }), throwsA(isA<AppFilesException>()));
  });

  test('validates all resource budgets', () {
    expect(
        () => AppFileUsageTask(location, entryLimit: 0), throwsArgumentError);
    expect(
        () => AppFileUsageTask(location, depthLimit: 33), throwsArgumentError);
    expect(() => AppFileUsageTask(location, timeLimit: Duration.zero),
        throwsArgumentError);
  });

  test('unsupported literal names are reported as excluded, not complete',
      () async {
    await File('${data.path}/literal\\name').writeAsBytes([1]);
    final value = await AppFileUsageTask(location).run();
    expect(value.scanned, 1);
    expect(value.excluded, 1);
    expect(value.stop, AppFileUsageStop.excluded);
    expect(value.bytes, 0);
  }, skip: Platform.isWindows);
}
