import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/network/nhentai_network/models.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/pages/nhentai/comments.dart';
import 'package:pica_comic/tools/translations.dart';

class _Assets extends CachingAssetBundle {
  final _avatar = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII=');

  @override
  Future<ByteData> load(String key) async {
    if (key == 'AssetManifest.bin') {
      return const StandardMessageCodec().encodeMessage(<String, Object?>{})!;
    }
    if (key == 'images/avatar_small.png') {
      return ByteData.sublistView(_avatar);
    }
    throw FlutterError('Unexpected fixture asset: $key');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  AppTranslation.translations = const {};
  late List<String> previousSettings;

  setUp(() {
    previousSettings = List.of(appdata.settings);
    appdata.settings[101] = '0';
  });
  tearDown(() => appdata.settings = previousSettings);

  Future<void> open(WidgetTester tester, NhentaiCommentsLoader loader) async {
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(splashFactory: NoSplash.splashFactory),
      home: Scaffold(
        body: DefaultAssetBundle(
          bundle: _Assets(),
          child: NhentaiCommentsPage('book', loader: loader),
        ),
      ),
    ));
  }

  void expectReadOnly() {
    expect(find.byType(TextField), findsNothing);
    expect(find.byIcon(Icons.send), findsNothing);
    expect(find.text('未完成'), findsNothing);
  }

  testWidgets('successful comments remain readable without sending controls',
      (tester) async {
    final response = Completer<Res<List<NhentaiComment>>>();
    var calls = 0;
    await open(tester, (id) {
      expect(id, 'book');
      calls++;
      return response.future;
    });
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    response.complete(Res([NhentaiComment('Author', '', 'Saved text', 0)]));
    await tester.pumpAndSettle();
    expect(find.text('Author'), findsOneWidget);
    expect(find.text('Saved text'), findsOneWidget);
    expectReadOnly();
    expect(calls, 1);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('empty successful comments have no unusable composer',
      (tester) async {
    await open(tester, (_) async => const Res([]));
    await tester.pumpAndSettle();
    expect(find.byType(CustomScrollView), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expectReadOnly();
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('network error retries through the existing reading flow',
      (tester) async {
    var calls = 0;
    await open(tester, (_) async {
      calls++;
      return calls == 1
          ? const Res.error('fixture failure')
          : Res([NhentaiComment('Retry author', '', 'Retry text', 0)]);
    });
    await tester.pumpAndSettle();
    expect(find.text('fixture failure'), findsOneWidget);
    expectReadOnly();
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(calls, 2);
    expect(find.text('fixture failure'), findsNothing);
    expect(find.text('Retry text'), findsOneWidget);
    expectReadOnly();
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('unmounted page ignores a late successful response',
      (tester) async {
    final response = Completer<Res<List<NhentaiComment>>>();
    await open(tester, (_) => response.future);
    final logic = StateController.find<NhentaiCommentsPageLogic>();
    await tester.pumpWidget(const SizedBox.shrink());
    expect(logic.isDisposed, isTrue);
    response.complete(Res([NhentaiComment('Late author', '', 'Late text', 0)]));
    await tester.pump();
    expect(logic.comments, isNull);
    expect(find.text('Late text'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('read-only list retains the bottom safe area', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(bottom: 24);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPadding);
    await open(tester, (_) async => const Res([]));
    await tester.pumpAndSettle();
    final padding = tester.widget<SliverPadding>(find.byType(SliverPadding));
    expect(padding.padding.resolve(TextDirection.ltr).top, 24);
    expectReadOnly();
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
