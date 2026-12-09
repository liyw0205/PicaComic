import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/local_library/library.dart';
import 'package:pica_comic/foundation/local_library/location.dart';
import 'package:pica_comic/foundation/local_library/scan.dart';
import 'package:pica_comic/foundation/page_translation/chapter_tasks.dart';
import 'package:pica_comic/foundation/page_translation/ocr_worker.dart';
import 'package:pica_comic/foundation/page_translation/ort.dart';
import 'package:pica_comic/foundation/page_translation/page_translation.dart';
import 'package:pica_comic/foundation/page_translation/translation_display_settings.dart';
import 'package:pica_comic/foundation/page_translation/translation_models.dart';
import 'package:pica_comic/foundation/page_translation/translation_provider.dart';
import 'package:pica_comic/foundation/page_translation/translation_style.dart';
import 'package:pica_comic/foundation/secret_store.dart';
import 'package:pica_comic/pages/reader/comic_reading_page.dart';
import 'package:pica_comic/pages/reader/translation_settings_dialog.dart';
import 'package:pica_comic/pages/reader/page_translation_text_dialog.dart';
import 'package:pica_comic/tools/translations.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
      'Linux native reader uses real OCR and the existing task pipeline',
      (tester) async {
    expect(Abi.current(), Abi.linuxX64);
    expect(ReaderTranslationTasks.available, isTrue);
    expect(OrtRuntime.libraryPath, isNull);
    final libraryPath = OrtRuntime.defaultLibraryPath();
    expect(File(libraryPath).existsSync(), isTrue);
    final temp = await Directory.systemTemp.createTemp('pica-linux-reader-');
    App.dataPath = App.cachePath = temp.path;
    appdata = Appdata();
    appdata.settings[9] = '1';
    appdata.settings[28] = '0';
    appdata.settings[45] = '';
    appdata.settings[50] = 'en';
    await AppTranslation.init();
    SecretStoreRegistry.configure(MemorySecretStore());

    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    var requests = 0;
    server.listen((request) async {
      requests++;
      final input = jsonDecode(await utf8.decoder.bind(request).join()) as Map;
      final content = (input['messages'] as List).last['content'] as String;
      final lines = (jsonDecode(content)['lines'] as List).cast<String>();
      expectSync(lines.join(' ').toUpperCase(), contains('WHAT ARE YOU'));
      request.response.headers.contentType = ContentType.json;
      request.response.write(jsonEncode({
        'choices': [
          {
            'message': {
              'content': jsonEncode({
                'translations': [
                  for (var i = 0; i < lines.length; i++)
                    'Translated fixture block $i'
                ]
              })
            }
          }
        ]
      }));
      await request.response.close();
    });
    final config = TranslationConfig('http://127.0.0.1:${server.port}',
        'fixture', 'synthetic-key', 'English');
    await config.save();

    const project = String.fromEnvironment('PICA_PROJECT_DIR');
    const models = String.fromEnvironment('PICA_OCR_MODELS');
    expect(project, isNotEmpty);
    expect(models, isNotEmpty);
    final original =
        await File('$project/test/fixtures/page_translation/sample_page.png')
            .readAsBytes();
    await TranslationModels.instance.directory.create(recursive: true);
    for (final file in TranslationModels.files) {
      await File('$models/${file.$1}')
          .copy('${TranslationModels.instance.directory.path}/${file.$1}');
    }
    for (final chapter in ['One', 'Two']) {
      final directory =
          await Directory('${temp.path}/Book/$chapter').create(recursive: true);
      for (final page in ['1', '2']) {
        await File('${directory.path}/$page.png').writeAsBytes(original);
      }
    }
    final local = LocalLibrary.instance;
    final scan = local.scan(
        LocalLibraryLocation.file('${temp.path}/Book', 'Fixture'),
        LocalScanMode.book);
    await scan.scan();
    await scan.commit();
    final root = local.index.roots.single;
    final book = local.index.books(root.id).single;
    final data = LocalFolderReadingData(book, root, local.index, local.images);
    final page = ComicReadingPage(data, 1, 1);
    final logic = StateController.find<ComicReadingPageLogic>();
    logic.urls = (await data.loadEp(1)).data;
    logic.isLoading = false;
    logic.tools = true;
    final queue = ReaderTranslationTasks.queue;
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await queue.clear();
      queue.dispose();
      logic.releaseImageTasks();
      logic.pageController.dispose();
      logic.scrollController.dispose();
      logic.focusNode.dispose();
      StateController.remove<ComicReadingPageLogic>();
      await OcrWorker.instance.dispose();
      PageTranslation.instance.close();
      local.images.close();
      local.index.close();
      await server.close(force: true);
      await temp.delete(recursive: true);
    });
    final scene = GlobalKey();
    await tester.pumpWidget(MaterialApp(
      navigatorKey: App.navigatorKey,
      home: OverlayWidget(Scaffold(
          body: RepaintBoundary(
        key: scene,
        child: StateBuilder<ComicReadingPageLogic>(
            builder: (logic) => Builder(
                builder: (context) => Stack(children: [
                      page.buildComicView(logic, context, data.id),
                      page.buildTopToolBar(logic, context)
                    ]))),
      ))),
    ));
    Future<void> until(bool Function() condition) async {
      for (var i = 0; i < 600 && !condition(); i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(condition(), isTrue);
      expect(tester.takeException(), isNull);
    }

    Future<void> action(String value) async {
      await tester.tap(find.byTooltip('图片翻译'.tl));
      await tester.pumpAndSettle();
      await tester.tap(find.byWidgetPredicate((widget) =>
          widget is PopupMenuItem<String> && widget.value == value));
      await tester.pump();
    }

    Future<String> imageHash(ui.Image image) async => sha256
        .convert((await image.toByteData())!.buffer.asUint8List())
        .toString();
    Future<void> painted(Uint8List bytes) async {
      final codec = await ui.instantiateImageCodec(bytes);
      final expected = (await codec.getNextFrame()).image;
      final hash = await imageHash(expected);
      expected.dispose();
      codec.dispose();
      var matched = false;
      for (var i = 0; i < 100 && !matched; i++) {
        await tester.pump(const Duration(milliseconds: 50));
        for (final image in tester
            .widgetList<RawImage>(find.byType(RawImage))
            .map((widget) => widget.image)
            .whereType<ui.Image>()) {
          if (await imageHash(image) == hash) matched = true;
        }
      }
      expect(matched, isTrue,
          reason: 'actual reader must paint expected pixels');
    }

    Future<String> screenshot() async {
      await tester.pump();
      final image = await (scene.currentContext!.findRenderObject()
              as RenderRepaintBoundary)
          .toImage();
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      return base64Encode(bytes!.buffer.asUint8List());
    }

    await painted(original);
    final before = await screenshot();
    await action('translate');
    await until(() => logic.translatedImage != null);
    expect(requests, 1);
    final translated = logic.translatedImage!.bytes;
    expect(translated, isNot(original));
    await painted(translated);
    final after = await screenshot();
    expect(after, isNot(before));
    await action('text');
    await until(
        () => find.byType(PageTranslationTextDialog).evaluate().isNotEmpty);
    expect(find.text('Translated fixture block 0'), findsOneWidget);
    expect(requests, 1);
    Navigator.of(tester.element(find.byType(PageTranslationTextDialog))).pop();
    await tester.pumpAndSettle();
    await action('original');
    await painted(original);
    await action('translate');
    await until(() => logic.translatedImage != null);
    expect(requests, 1);
    await action('settings');
    await until(
        () => find.byType(TranslationSettingsDialog).evaluate().isNotEmpty);
    Navigator.of(tester.element(find.byType(TranslationSettingsDialog))).pop();
    await until(() => logic.translatingGeneration == null);
    expect(requests, 1);

    await action('chapter');
    await until(
        () => queue.list().singleOrNull?.state == ChapterState.finished);
    expect(queue.list().single.done, 2);
    expect(requests, 2);
    expect(find.byType(ChapterTranslationTasksPage), findsOneWidget);
    App.navigatorKey.currentState!.pop();
    await tester.pumpAndSettle();
    ReaderTranslationTasks.enqueue(data, 2, 2, config);
    final second =
        queue.list().firstWhere((task) => task.state != ChapterState.finished);
    queue.pause(second.id);
    await queue.idle;
    ReaderTranslationTasks.restore();
    await queue.idle;
    expect(requests, 2);
    expect(queue.list().firstWhere((task) => task.id == second.id).state,
        ChapterState.paused);
    queue.resume(second.id);
    await until(() =>
        queue.list().every((task) => task.state == ChapterState.finished));
    expect(requests, 4);

    await action('book');
    await until(() => logic.autoLanguage == 'English');
    await queue.idle;
    expect(requests, 4);
    logic.disableTranslationDisplay();
    await page.restoreBookTranslation(logic, 1, logic.loadGeneration);
    await until(() => logic.autoImages.containsKey(0));
    expect(logic.autoLanguage, 'English');
    for (var i = 0; i < 3; i++) {
      logic.jumpToPage(2);
      await tester.pump(const Duration(milliseconds: 50));
      logic.jumpToPage(1);
      await tester.pump(const Duration(milliseconds: 50));
    }
    await until(() => logic.autoImages.containsKey(0));
    await queue.idle;
    expect(requests, 4);
    final oldImage = logic.autoImages[0];
    await TranslationDisplaySettings.instance.save(const TranslationStyle(
        plate: TranslationPlate.black, removal: TranslationRemoval.plate));
    await until(
        () => logic.autoImages[0] != null && logic.autoImages[0] != oldImage);
    expect(requests, 4);
    final reopened = PageTranslation('${temp.path}/page_translation.db',
        (_) async => throw StateError('cache reopen must not run OCR'));
    expect(
        await reopened.cachedImage(
            data.translationPage(1, 0), 'English', () async => original),
        isNotNull);
    reopened.close();
    await action('recognize');
    await until(() => logic.translatingGeneration == null && requests == 5);
    expect(
        PageTranslation.instance
            .entryFor(data.translationPage(1, 0), 'English')!
            .blocks
            .first
            .confidences,
        isNotEmpty);
    expect(OrtRuntime.libraryPath, isNull);
    binding.reportData = {
      'runtime': Platform.version,
      'executable': Platform.resolvedExecutable,
      'library': libraryPath,
      'librarySha256':
          (await sha256.bind(File(libraryPath).openRead()).first).toString(),
      'requests': requests,
      'checks': [
        'default runtime and real models',
        'original and translated pixels',
        'manual cache reuse',
        'settings cancellation',
        'chapter cache reuse',
        'pause and restore without sends',
        'resume remaining chapter',
        'book restoration',
        'fast navigation return',
        'style redraw without sends',
        'persistent cache reopen',
        'page translation dialog without sends',
        'explicit recognition and translation'
      ],
      'originalScreenshot': before,
      'translatedScreenshot': after,
      'notes':
          'Native Flutter AOT profile with local source/service and synthetic credentials; '
              'not release-app memory, real paid service or system credential validation.'
    };
  });
}
