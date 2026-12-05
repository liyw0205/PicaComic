import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:dio/dio.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/saucenao_search.dart';
import 'package:pica_comic/foundation/secret_store.dart';
import 'package:pica_comic/network/saucenao.dart';
import 'package:pica_comic/pages/saucenao_page.dart';
import 'package:pica_comic/pages/tools.dart';
import 'package:pica_comic/tools/translations.dart';

class _Store extends MemorySecretStore {
  bool failWrite = false, failRead = false;
  int writes = 0;
  @override
  Future<String?> read(String key) async {
    if (failRead) throw StateError('private backend');
    return super.read(key);
  }

  @override
  Future<void> write(String key, String value) async {
    writes++;
    if (failWrite) throw StateError('private-key');
    await super.write(key, value);
  }
}

class _Client extends SauceNaoClient {
  _Client() : super(dio: Dio());
  bool pending = false;
  SauceNaoError? failure;
  List<SauceNaoResult> results = [];
  int thumbnailCalls = 0;
  final requests = <({
    SauceNaoInput input,
    CancelToken token,
    Completer<List<SauceNaoResult>> reply
  })>[];
  @override
  Future<List<SauceNaoResult>> search(
      SauceNaoInput input, SauceNaoConfig config, CancelToken cancelToken,
      {ProgressCallback? onSendProgress}) {
    final reply = Completer<List<SauceNaoResult>>();
    requests.add((input: input, token: cancelToken, reply: reply));
    if (!pending) {
      if (failure != null) {
        reply.completeError(failure!);
      } else {
        reply.complete(results);
      }
    }
    return reply.future;
  }

  @override
  Future<Uint8List> thumbnail(Uri uri, CancelToken token) async {
    thumbnailCalls++;
    throw const SauceNaoError(SauceNaoFailure.invalidImage);
  }
}

Future<Uint8List> _png() async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawColor(const ui.Color(0xff259274), ui.BlendMode.src);
  final picture = recorder.endRecording();
  final image = await picture.toImage(16, 24);
  try {
    return (await image.toByteData(format: ui.ImageByteFormat.png))!
        .buffer
        .asUint8List();
  } finally {
    image.dispose();
    picture.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Store store;
  late _Client client;
  late SauceNaoSearchController controller;
  final links = [
    Uri.parse('https://nhentai.net/g/123/'),
    Uri.parse('https://example.com/source/123')
  ];
  SauceNaoResult item({String title = 'Matched work'}) => SauceNaoResult(
      title: title,
      details: 'Author',
      similarity: 94.52,
      thumbnail: Uri.parse('https://example.com/thumbnail.png'),
      links: links);

  setUpAll(() async {
    final data =
        jsonDecode(await File('assets/translation.json').readAsString()) as Map;
    AppTranslation.translations = {
      for (final locale in data.entries)
        locale.key as String: Map<String, String>.from(locale.value as Map),
    };
  });
  setUp(() {
    store = _Store();
    client = _Client();
    appdata.settings[50] = 'cn';
  });
  tearDown(() {
    client.close();
  });

  Future<void> pumpPage(
    WidgetTester tester, {
    Future<XFile?> Function()? picker,
    Future<void> Function(Uri)? opener,
    Future<void> Function()? website,
    double scale = 1,
  }) async {
    controller = SauceNaoSearchController(
        client: client, settings: SauceNaoSettingsStore(store));
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(splashFactory: NoSplash.splashFactory),
      builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: child!),
      home: RepaintBoundary(
          key: const ValueKey('sauce_capture'),
          child: SauceNaoPage(
              controller: controller,
              pickImage: picker ?? () async => null,
              openResult: opener ?? (_) async {},
              openWebsite: website ?? () async {})),
    ));
    await tester.pumpAndSettle();
  }

  Future<void> enterUrl(WidgetTester tester,
      [String value = 'https://example.com/image.png']) async {
    await tester.tap(find.text('链接'.tl));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('sauce_url')), value);
    await tester.pump();
  }

  Future<void> fileWork(WidgetTester tester) async {
    await tester.runAsync(() async {
      for (var i = 0; i < 100; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await tester.pump();
        if (find
            .byKey(const ValueKey('sauce_reading_image'))
            .evaluate()
            .isEmpty) break;
      }
    });
    await tester.pumpAndSettle();
  }

  testWidgets(
      'URL search is explicit, keeps text-only results and opens each source',
      (tester) async {
    final opened = <Uri>[];
    var websites = 0;
    client.results = [item()];
    await pumpPage(tester,
        opener: (uri) async => opened.add(uri),
        website: () async {
          websites++;
        });
    await enterUrl(tester);
    expect(client.requests, isEmpty);
    await tester.tap(find.byKey(const ValueKey('sauce_search')));
    await tester.pumpAndSettle();
    expect(find.text('Matched work'), findsOneWidget);
    expect(find.text('94.52%'), findsOneWidget);
    expect(find.byIcon(Icons.broken_image_outlined), findsOneWidget);
    for (final link in links) {
      final button = find.byKey(ValueKey('sauce_link_$link'));
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pumpAndSettle();
    }
    expect(opened, links);
    await tester.tap(find.byKey(const ValueKey('sauce_website')));
    await tester.pumpAndSettle();
    expect(websites, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('invalid URL never sends a request', (tester) async {
    await pumpPage(tester);
    await enterUrl(tester, 'file:///private');
    expect(find.text('请输入有效的 HTTP(S) 图片地址'.tl), findsOneWidget);
    final button =
        tester.widget<FilledButton>(find.byKey(const ValueKey('sauce_search')));
    expect(button.onPressed, isNull);
    expect(client.requests, isEmpty);
  });

  testWidgets('secure settings read failure is visible and retryable',
      (tester) async {
    store.failRead = true;
    await pumpPage(tester);
    expect(controller.settingsReady, isFalse);
    expect(find.text('搜图配置读取或保存失败'.tl), findsOneWidget);
    store.failRead = false;
    await tester.tap(find.byTooltip('重新读取配置'.tl));
    await tester.pumpAndSettle();
    expect(controller.settingsReady, isTrue);
    expect(find.text('搜图配置读取或保存失败'.tl), findsNothing);
  });

  testWidgets('corrupt settings are repaired only after dialog confirmation',
      (tester) async {
    await store.write(SauceNaoConfig.storageKey, '{broken');
    await pumpPage(tester);
    expect(controller.settingsReady, isFalse);
    await tester.tap(find.byKey(const ValueKey('sauce_config')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('sauce_save_config')));
    await tester.pumpAndSettle();
    expect(controller.settingsReady, isTrue);
    expect(
        SauceNaoConfig.decode((await store.read(SauceNaoConfig.storageKey))!)
            .databases,
        isEmpty);
  });

  testWidgets('clipboard paste accepts a current URL without auto searching',
      (tester) async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            SystemChannels.platform,
            (call) async => call.method == 'Clipboard.getData'
                ? {'text': 'https://example.com/pasted.png'}
                : null);
    addTearDown(() => TestDefaultBinaryMessengerBinding
        .instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null));
    await pumpPage(tester);
    await enterUrl(tester);
    await tester.tap(find.byTooltip('粘贴'.tl));
    await tester.pumpAndSettle();
    expect((controller.input as SauceNaoUrl).uri.path, '/pasted.png');
    expect(client.requests, isEmpty);
  });

  testWidgets('a same-URL new query replaces the old thumbnail future',
      (tester) async {
    client.results = [item()];
    await pumpPage(tester);
    await enterUrl(tester);
    await tester.tap(find.byKey(const ValueKey('sauce_search')));
    await tester.pumpAndSettle();
    expect(client.thumbnailCalls, 1);
    await tester.tap(find.byKey(const ValueKey('sauce_search')));
    await tester.pumpAndSettle();
    expect(client.requests, hasLength(2));
    expect(client.thumbnailCalls, 2);
  });

  testWidgets('late clipboard results cannot replace newly typed input',
      (tester) async {
    final clipboard = Completer<Object?>();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.getData') return clipboard.future;
      return null;
    });
    addTearDown(() => TestDefaultBinaryMessengerBinding
        .instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null));
    await pumpPage(tester);
    await enterUrl(tester);
    await tester.tap(find.byTooltip('粘贴'.tl));
    await tester.pump();
    await tester.enterText(find.byKey(const ValueKey('sauce_url')),
        'https://example.com/typed.png');
    clipboard.complete({'text': 'https://example.com/old.png'});
    await tester.pumpAndSettle();
    expect((controller.input as SauceNaoUrl).uri.path, '/typed.png');
    expect(client.requests, isEmpty);
  });

  testWidgets('closing before the file picker returns ignores its result',
      (tester) async {
    final picked = Completer<XFile?>();
    await pumpPage(tester, picker: () => picked.future);
    await tester.tap(find.byKey(const ValueKey('sauce_pick')));
    await tester.pump();
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    picked.complete(XFile.fromData(Uint8List(12), name: 'late.png'));
    await tester.pumpAndSettle();
    expect(controller.input, isNull);
    expect(client.requests, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'empty and failed queries have distinct states and explicit retry',
      (tester) async {
    await pumpPage(tester);
    await enterUrl(tester);
    await tester.tap(find.byKey(const ValueKey('sauce_search')));
    await tester.pumpAndSettle();
    expect(find.text('没有找到匹配结果'.tl), findsOneWidget);
    client.failure = const SauceNaoError(SauceNaoFailure.rateLimited);
    await tester.tap(find.byKey(const ValueKey('sauce_search')));
    await tester.pumpAndSettle();
    expect(find.text(client.failure!.message.tl), findsOneWidget);
    expect(find.text('没有找到匹配结果'.tl), findsNothing);
    expect(client.requests, hasLength(2));
    client.failure = null;
    client.results = [item()];
    await tester.tap(find.byKey(const ValueKey('sauce_search')));
    await tester.pumpAndSettle();
    expect(find.text('Matched work'), findsOneWidget);
    expect(client.requests, hasLength(3));
  });

  testWidgets('stop and input replacement reject late results', (tester) async {
    client.pending = true;
    await pumpPage(tester);
    await enterUrl(tester);
    await tester.tap(find.byKey(const ValueKey('sauce_search')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('sauce_search')));
    await tester.pump();
    expect(client.requests.single.token.isCancelled, isTrue);
    client.requests.single.reply.complete([item()]);
    await tester.pumpAndSettle();
    expect(find.text('Matched work'), findsNothing);
    expect(find.text('已停止搜索'.tl), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('sauce_search')));
    await tester.pump();
    await tester.enterText(
        find.byKey(const ValueKey('sauce_url')), 'https://example.com/new.png');
    client.requests.last.reply.complete([item()]);
    await tester.pumpAndSettle();
    expect(client.requests.last.token.isCancelled, isTrue);
    expect(find.text('Matched work'), findsNothing);
  });

  testWidgets('closing the page cancels a query and ignores its late response',
      (tester) async {
    client.pending = true;
    await pumpPage(tester);
    await enterUrl(tester);
    await tester.tap(find.byKey(const ValueKey('sauce_search')));
    await tester.pump();
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    client.requests.single.reply.complete([item()]);
    await tester.pumpAndSettle();
    expect(client.requests.single.token.isCancelled, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('image selection uses original bytes and can be cleared',
      (tester) async {
    final bytes = (await tester.runAsync(_png))!;
    await pumpPage(tester,
        picker: () async => XFile.fromData(bytes, name: 'private-name.png'));
    await tester.tap(find.byKey(const ValueKey('sauce_pick')));
    await fileWork(tester);
    expect(controller.input, isA<SauceNaoImage>());
    expect((controller.input as SauceNaoImage).bytes, bytes);
    expect(find.byType(Image), findsOneWidget);
    expect(client.requests, isEmpty);
    await tester.tap(find.byKey(const ValueKey('sauce_search')));
    await tester.pumpAndSettle();
    expect(client.requests.single.input, isA<SauceNaoImage>());
    await tester.tap(find.byKey(const ValueKey('sauce_clear')));
    await tester.pumpAndSettle();
    expect(controller.input, isNull);
    expect(find.byType(Image), findsNothing);
  });

  testWidgets(
      'cancelled selection and a picker returning after mode change do not overwrite URL',
      (tester) async {
    final picked = Completer<XFile?>();
    await pumpPage(tester, picker: () => picked.future);
    await tester.tap(find.byKey(const ValueKey('sauce_pick')));
    await tester.pump();
    await enterUrl(tester);
    picked.complete(XFile.fromData(Uint8List(12), name: 'late.png'));
    await tester.pumpAndSettle();
    expect(controller.input, isA<SauceNaoUrl>());
    expect(find.text('图片无法读取或格式不支持'.tl), findsNothing);
    expect(client.requests, isEmpty);
  });

  testWidgets('bad image and closing before picker completes never upload',
      (tester) async {
    await pumpPage(tester,
        picker: () async => XFile.fromData(Uint8List(12), name: 'bad.png'));
    await tester.tap(find.byKey(const ValueKey('sauce_pick')));
    await fileWork(tester);
    expect(find.text('图片无法读取或格式不支持'.tl), findsOneWidget);
    expect(client.requests, isEmpty);
    expect(controller.input, isNull);
  });

  testWidgets('config cancel does not write and Key is obscured by default',
      (tester) async {
    await pumpPage(tester);
    await tester.tap(find.byKey(const ValueKey('sauce_config')));
    await tester.pumpAndSettle();
    final keyField = find.byKey(const ValueKey('sauce_key'));
    expect(tester.widget<TextField>(keyField).obscureText, isTrue);
    await tester.tap(find.byTooltip('显示 API Key'.tl));
    await tester.pump();
    expect(tester.widget<TextField>(keyField).obscureText, isFalse);
    await tester.enterText(keyField, 'private-key');
    await tester.tap(find.text('取消'.tl));
    await tester.pumpAndSettle();
    expect(store.writes, 0);
    expect(controller.config.apiKey, isEmpty);
  });

  testWidgets('config saves stable database IDs only after a successful write',
      (tester) async {
    await pumpPage(tester);
    await tester.tap(find.byKey(const ValueKey('sauce_config')));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.byKey(const ValueKey('sauce_key')), 'private-key');
    await tester.enterText(
        find.byKey(const ValueKey('sauce_database_filter')), 'pixiv');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('sauce_database_5')));
    store.failWrite = true;
    await tester.tap(find.byKey(const ValueKey('sauce_save_config')));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(
        find.descendant(
            of: find.byType(AlertDialog),
            matching: find.text('搜图配置读取或保存失败'.tl)),
        findsOneWidget);
    expect(controller.config.apiKey, isEmpty);
    expect(await store.read(SauceNaoConfig.storageKey), isNull);
    store.failWrite = false;
    await tester.tap(find.byKey(const ValueKey('sauce_save_config')));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(controller.config.apiKey, 'private-key');
    expect(controller.config.databases, {5});
    expect(
        (jsonDecode((await store.read(SauceNaoConfig.storageKey))!)
            as Map)['databases'],
        [5]);
  });

  for (final locale in ['cn', 'tw', 'en']) {
    testWidgets('320px large-text input, results and settings fit: $locale',
        (tester) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      appdata.settings[50] = locale;
      client.results = [item(title: 'Very long title ' * 12)];
      await pumpPage(tester, scale: 2);
      await enterUrl(tester);
      await tester.tap(find.byKey(const ValueKey('sauce_search')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.tap(find.byKey(const ValueKey('sauce_config')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('取消'.tl));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('desktop preview renders image pixels and content stays bounded',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    appdata.settings[50] = 'en';
    final bytes = (await tester.runAsync(_png))!;
    await pumpPage(tester,
        picker: () async => XFile.fromData(bytes, name: 'preview.png'));
    await tester.tap(find.byKey(const ValueKey('sauce_pick')));
    await fileWork(tester);
    await tester.runAsync(() async {
      for (var i = 0; i < 100; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await tester.pump();
        final images = find.byType(RawImage).evaluate();
        if (images.isNotEmpty &&
            (images.single.widget as RawImage).image != null) return;
      }
      throw StateError('Preview image has not decoded');
    });
    await tester.pump();
    final position = tester.getRect(find.byType(Image)).center;
    final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(const ValueKey('sauce_capture')));
    final screenshot =
        (await tester.runAsync(() => boundary.toImage(pixelRatio: 1)))!;
    try {
      final pixels = (await tester.runAsync(
          () => screenshot.toByteData(format: ui.ImageByteFormat.rawRgba)))!;
      final offset =
          (position.dy.floor() * screenshot.width + position.dx.floor()) * 4;
      expect(pixels.getUint8(offset + 1),
          greaterThan(pixels.getUint8(offset) + 30));
    } finally {
      screenshot.dispose();
    }
    expect(tester.getSize(find.byType(CustomScrollView)).width, 900);
    client.results = [item(title: 'A long desktop title ' * 12)];
    await enterUrl(tester);
    await tester.tap(find.byKey(const ValueKey('sauce_search')));
    await tester.pumpAndSettle();
    expect(find.text(client.results.single.title), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'real tools entry opens native SauceNAO and retains the bot entry',
      (tester) async {
    final previousStore = SecretStoreRegistry.instance;
    final previousNavigator = App.mainNavigatorKey;
    SecretStoreRegistry.instance = store;
    App.mainNavigatorKey = App.navigatorKey;
    addTearDown(() {
      SecretStoreRegistry.instance = previousStore;
      App.mainNavigatorKey = previousNavigator;
    });
    await tester.pumpWidget(MaterialApp(
        navigatorKey: App.navigatorKey,
        theme: ThemeData(splashFactory: NoSplash.splashFactory),
        home: Scaffold(
            body:
                TextButton(onPressed: openTool, child: const Text('Tools')))));
    await tester.tap(find.text('Tools'));
    await tester.pumpAndSettle();
    expect(find.text('图片搜索 [搜图bot酱]'.tl), findsOneWidget);
    await tester.tap(find.text('图片搜索 [SauceNAO]'.tl));
    await tester.pumpAndSettle();
    expect(find.byType(SauceNaoPage), findsOneWidget);
    expect(find.byKey(const ValueKey('sauce_pick')), findsOneWidget);
    expect(find.byKey(const ValueKey('sauce_website')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
