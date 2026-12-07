import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:local_auth_platform_interface/local_auth_platform_interface.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/foundation/app_page_route.dart';
import 'package:pica_comic/foundation/data_maintenance.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/history_widget.dart';
import 'package:pica_comic/foundation/history_widget_launch.dart';
import 'package:pica_comic/foundation/history_widget_launch_controller.dart';
import 'package:pica_comic/foundation/download_foreground_launch_controller.dart';
import 'package:pica_comic/foundation/local_library/file_access.dart';
import 'package:pica_comic/foundation/local_library/images.dart';
import 'package:pica_comic/foundation/local_library/index.dart';
import 'package:pica_comic/foundation/local_library/library.dart';
import 'package:pica_comic/foundation/local_library/location.dart';
import 'package:pica_comic/foundation/local_library/scan.dart';
import 'package:pica_comic/pages/reader/comic_reading_page.dart';
import 'package:pica_comic/pages/reader/history_widget_navigation.dart';
import 'package:pica_comic/pages/reader/history_widget_reader.dart';
import 'package:pica_comic/pages/auth_page.dart';
import 'package:pica_comic/pages/main_page.dart';
import 'package:pica_comic/pages/download_foreground_navigation.dart';
import 'package:pica_comic/pages/downloading_page.dart';
import 'package:pica_comic/tools/download_foreground_platform.dart';
import 'package:pica_comic/tools/history_widget_platform.dart';
import 'package:pica_comic/tools/translations.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _History extends HistoryManager {
  _History() : super.create();
  bool fail = false;
  @override
  Future<void> saveData() async {}
  @override
  Future<void> saveReadHistory(History history, [bool updateMePage = true]) =>
      fail
          ? Future.error(StateError('fixture save failure'))
          : super.saveReadHistory(history, updateMePage);
}

class _Platform extends HistoryWidgetPlatform {
  _Platform() : super(supported: true);
  HistoryWidgetLaunch? pending;
  void Function()? listener;
  @override
  void listenForLaunches(void Function() onAvailable) => listener = onAvailable;
  @override
  void stopListeningForLaunches() => listener = null;
  @override
  Future<HistoryWidgetLaunch?> takeLaunch() async {
    final result = pending;
    pending = null;
    return result;
  }

  void click(int sequence, String book) {
    pending = HistoryWidgetLaunch(
        eventId: '12345678-1234-1234-1234-123456789abc/$sequence',
        identity: HistoryWidgetIdentity(
            type: -1, sourceKey: 'local-folder', target: book));
    listener?.call();
  }
}

class _Auth extends LocalAuthPlatform {
  bool result = false;
  int calls = 0;
  @override
  Future<bool> authenticate(
      {required String localizedReason,
      required Iterable<AuthMessages> authMessages,
      AuthenticationOptions options = const AuthenticationOptions()}) async {
    calls++;
    return result;
  }
}

class _DownloadsPlatform extends DownloadForegroundLaunchPlatform {
  _DownloadsPlatform() : super(supported: true);
  bool pending = false;
  void Function()? available;
  @override
  Future<bool> take() async {
    final value = pending;
    pending = false;
    return value;
  }

  @override
  void listen(void Function() callback) => available = callback;
  @override
  void stopListening() => available = null;
  void click() {
    pending = true;
    available?.call();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory suite, root;
  late LocalLibraryIndex index;
  late LocalLibraryImages images;
  late _History history;
  late HistoryWidgetNavigation navigation;
  late HistoryWidgetLaunchController controller;
  late _Platform platform;
  late LocalFolderReadingData first, second;
  late List<String> previousSettings;
  late List<String> previousFirstUse;
  late HistoryManager? oldHistory;
  late GlobalKey<NavigatorState>? oldMainKey;
  late bool oldAuthLock, oldAuthInitial;

  setUpAll(() async {
    suite = await Directory.systemTemp.createTemp('widget-navigation-suite-');
    App.dataPath = App.cachePath = suite.path;
    AppTranslation.translations = {};
  });
  tearDownAll(() => suite.delete(recursive: true));
  setUp(() async {
    root = await suite.createTemp('case-');
    previousSettings = List.of(appdata.settings);
    previousFirstUse = List.of(appdata.firstUse);
    appdata.firstUse[3] = '1';
    for (final index in [13, 14, 91]) {
      appdata.settings[index] = '0';
    }
    appdata.settings[9] = '1';
    appdata.settings[45] = '';
    oldHistory = HistoryManager.cache;
    oldMainKey = App.mainNavigatorKey;
    oldAuthLock = AuthPage.lock;
    oldAuthInitial = AuthPage.initial;
    App.mainNavigatorKey = GlobalKey<NavigatorState>();
    history = _History();
    HistoryManager.cache = history;
    await history.init(
        databasePath: '${root.path}/history', importLegacy: false);
    index = LocalLibraryIndex('${root.path}/local');
    images = LocalLibraryImages();
    final png = image.encodePng(image.Image(width: 40, height: 60));
    Future<LocalFolderReadingData> book(String title) async {
      final folder = await Directory('${root.path}/$title').create();
      for (var i = 1; i <= 3; i++) {
        await File('${folder.path}/$i.png').writeAsBytes(png);
      }
      final location = LocalLibraryLocation.file(folder.path, title);
      final scope = await index.beginScan(location, LocalScanMode.book);
      final scanned = await LocalLibraryScanner(LocalFileDirectoryAccess())
          .scan(location.root, mode: LocalScanMode.book);
      expect(await index.applyScan(scope, scanned), isTrue);
      final selectedRoot =
          index.roots.firstWhere((value) => value.location.key == location.key);
      final selected = index.books(selectedRoot.id).single;
      await history.addHistory(History(HistoryType.localFolder, DateTime.now(),
          title, '', '', 1, 2, selected.id));
      await index.savePosition(selected, 1, 2);
      return LocalFolderReadingData(selected, selectedRoot, index, images);
    }

    first = await book('First');
    second = await book('Second');
    platform = _Platform();
    navigation = HistoryWidgetNavigation(
        reader: HistoryWidgetReader(localLibrary: LocalLibrary(index, images)));
    controller = HistoryWidgetLaunchController(
        platform: platform,
        isReady: () => navigation.isReady,
        isAllowed: () => navigation.isAllowed,
        open: navigation.open);
    navigation.onReadinessChanged = controller.readinessChanged;
    navigation.start();
  });
  tearDown(() async {
    navigation.close();
    await controller.close();
    await DataMaintenance.waitForIdle();
    images.close();
    index.close();
    history.close();
    HistoryManager.cache = oldHistory;
    App.mainNavigatorKey = oldMainKey;
    AuthPage.lock = oldAuthLock;
    AuthPage.initial = oldAuthInitial;
    appdata.settings = previousSettings;
    appdata.firstUse = previousFirstUse;
    await root.delete(recursive: true);
  });

  Future<void> mount(WidgetTester tester) async {
    await tester.pumpWidget(MaterialApp(
        navigatorKey: App.navigatorKey,
        navigatorObservers: [navigation.observer],
        builder: (_, child) => OverlayWidget(child!),
        onGenerateRoute: (_) => AppPageRoute(
            builder: (_) => Scaffold(
                    body: Navigator(
                  key: App.mainNavigatorKey,
                  onGenerateRoute: (_) => AppPageRoute(
                      builder: (_) => const Scaffold(body: Text('Home'))),
                )))));
    await tester.pump(const Duration(milliseconds: 400));
    controller.start();
    await tester.pump();
  }

  Future<void> drive(WidgetTester tester, bool Function() done) async {
    for (var i = 0; i < 60; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await tester.pump(const Duration(milliseconds: 20));
      if (done()) {
        await tester.pump();
        return;
      }
    }
    expect(done(), isTrue, reason: 'widget navigation did not finish');
  }

  _DownloadsPlatform bindDownloads() {
    final platform = _DownloadsPlatform();
    final downloads = DownloadForegroundNavigation(navigation);
    final launches = DownloadForegroundLaunchController(
        platform: platform,
        isReady: () => downloads.isReady,
        open: downloads.open);
    navigation.onReadinessChanged = () {
      controller.readinessChanged();
      launches.readinessChanged();
    };
    launches.start();
    addTearDown(launches.close);
    return platform;
  }

  testWidgets(
      'download notification opens the existing popup without disposing the reader and reuses it',
      (tester) async {
    await tester.runAsync(() async {
      await mount(tester);
      final reader = ComicReadingPage(first, 2, 1);
      unawaited(App.globalTo(() => reader));
      await drive(tester,
          () => ComicReadingPage.active == reader && navigation.isReady);
      final logic = StateController.find<ComicReadingPageLogic>();
      final downloads = bindDownloads();
      downloads.click();
      await drive(
          tester,
          () =>
              DownloadForegroundNavigation(navigation).isReady &&
              find.byType(DownloadingPage).evaluate().length == 1);
      expect(ComicReadingPage.active, same(reader));
      expect(StateController.find<ComicReadingPageLogic>(), same(logic));
      downloads.click();
      await drive(tester, () => !downloads.pending);
      expect(find.byType(DownloadingPage), findsOneWidget);
      expect(navigation.observer.routes.whereType<PopUpWidget>().length, 1);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      expect(await reader.exited, isTrue);
    });
  });

  testWidgets(
      'download click waits through original AuthPage rejection then opens only after unlock',
      (tester) async {
    final previous = LocalAuthPlatform.instance;
    final auth = _Auth();
    LocalAuthPlatform.instance = auth;
    addTearDown(() => LocalAuthPlatform.instance = previous);
    await tester.runAsync(() async {
      await mount(tester);
      final downloads = bindDownloads();
      appdata.settings[13] = '1';
      AuthPage.initial = false;
      WidgetsBinding.instance
          .handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      unawaited(App.globalTo(() => const AuthPage()));
      await drive(tester, () => auth.calls == 1 && AuthPage.lock);
      downloads.click();
      await tester.pump(const Duration(milliseconds: 400));
      expect(downloads.pending, isTrue);
      expect(find.byType(DownloadingPage), findsNothing);
      auth.result = true;
      await tester.tap(find.byType(AuthPage));
      await drive(
          tester, () => find.byType(DownloadingPage).evaluate().length == 1);
      expect(AuthPage.lock, isFalse);
      expect(find.byType(AuthPage), findsNothing);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    });
  });

  testWidgets(
      'cold download click mounts original MainPage after authentication before opening',
      (tester) async {
    final previous = LocalAuthPlatform.instance;
    final auth = _Auth();
    LocalAuthPlatform.instance = auth;
    addTearDown(() => LocalAuthPlatform.instance = previous);
    await tester.runAsync(() async {
      SharedPreferences.setMockInitialValues({});
      for (final index in [2, 23, 61]) {
        appdata.settings[index] = '0';
      }
      appdata.settings[13] = '1';
      AuthPage.initial = true;
      WidgetsBinding.instance
          .handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final downloads = bindDownloads();
      downloads.click();
      await tester.pumpWidget(MaterialApp(
          navigatorKey: App.navigatorKey,
          navigatorObservers: [navigation.observer],
          builder: (_, child) => OverlayWidget(child!),
          onGenerateRoute: (_) =>
              AppPageRoute(builder: (_) => const AuthPage())));
      await drive(tester, () => auth.calls == 1 && AuthPage.lock);
      expect(downloads.pending, isTrue);
      expect(find.byType(DownloadingPage), findsNothing);
      auth.result = true;
      await tester.tap(find.byType(AuthPage));
      await drive(
          tester, () => find.byType(DownloadingPage).evaluate().length == 1);
      expect(find.byType(MainPage), findsOneWidget);
      expect(AuthPage.lock, isFalse);
      expect(downloads.pending, isFalse);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    });
  });

  testWidgets(
      'background download click waits for foreground without stopping the queue',
      (tester) async {
    await tester.runAsync(() async {
      await mount(tester);
      final downloads = bindDownloads();
      navigation.lifecycleChanged(AppLifecycleState.paused);
      downloads.click();
      await tester.pump(const Duration(milliseconds: 400));
      expect(downloads.pending, isTrue);
      expect(find.byType(DownloadingPage), findsNothing);
      navigation.lifecycleChanged(AppLifecycleState.resumed);
      await drive(
          tester, () => find.byType(DownloadingPage).evaluate().length == 1);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    });
  });

  testWidgets('download click does not dismiss or bypass an active dialog',
      (tester) async {
    await tester.runAsync(() async {
      await mount(tester);
      final downloads = bindDownloads();
      unawaited(showDialog<void>(
          context: App.globalContext!,
          builder: (_) => const AlertDialog(title: Text('Confirm'))));
      await tester.pump(const Duration(milliseconds: 400));
      downloads.click();
      await tester.pump(const Duration(milliseconds: 400));
      expect(downloads.pending, isTrue);
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.byType(DownloadingPage), findsNothing);
      App.globalBack();
      await drive(
          tester, () => find.byType(DownloadingPage).evaluate().length == 1);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    });
  });

  testWidgets(
      'cold local click opens saved page; same-book click keeps the live reader',
      (tester) async {
    await tester.runAsync(() async {
      platform.click(1, first.id);
      await mount(tester);
      await drive(
          tester, () => ComicReadingPage.active?.readingData.id == first.id);
      final page = ComicReadingPage.active!;
      final logic = StateController.find<ComicReadingPageLogic>();
      expect(page.initialPage, 2);
      platform.click(2, first.id);
      await drive(tester, () => platform.pending == null);
      expect(ComicReadingPage.active, same(page));
      expect(StateController.find<ComicReadingPageLogic>(), same(logic));
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      expect(await page.exited, isTrue);
    });
  });

  for (final inner in [false, true]) {
    testWidgets(
        'switching an existing ${inner ? 'inner' : 'root'} reader waits for save and disposal',
        (tester) async {
      await tester.runAsync(() async {
        await mount(tester);
        final oldPage = ComicReadingPage(first, 3, 1);
        final navigator = inner
            ? App.mainNavigatorKey!.currentState!
            : App.navigatorKey.currentState!;
        unawaited(navigator.push(AppPageRoute(builder: (_) => oldPage)));
        await drive(tester,
            () => ComicReadingPage.active == oldPage && navigation.isReady);
        final oldLogic = StateController.find<ComicReadingPageLogic>();
        platform.click(1, second.id);
        await drive(
            tester, () => ComicReadingPage.active?.readingData.id == second.id);
        expect(await oldPage.exited, isTrue);
        expect(oldLogic.isDisposed, isTrue);
        expect(
            StateController.find<ComicReadingPageLogic>().isDisposed, isFalse);
        expect(history.findSync(first.id)!.page, 3);
        expect(index.position(first.id)!.page,
            first.book.chapters.single.pages[2].id);
        expect(ComicReadingPage.active!.initialPage, 2);
        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      });
    });
  }

  testWidgets(
      'save failure leaves the old reader mounted instead of trusting maintenance idle',
      (tester) async {
    await tester.runAsync(() async {
      await mount(tester);
      final oldPage = ComicReadingPage(first, 3, 1);
      unawaited(App.globalTo(() => oldPage));
      await drive(tester,
          () => ComicReadingPage.active == oldPage && navigation.isReady);
      history.fail = true;
      platform.click(1, second.id);
      await drive(tester, () => platform.pending == null);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await tester.pump(const Duration(milliseconds: 400));
      expect(ComicReadingPage.active, same(oldPage));
      expect(StateController.find<ComicReadingPageLogic>().isDisposed, isFalse);
      history.fail = false;
      await Future<void>.delayed(const Duration(seconds: 2));
      await tester.pump();
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    });
  });

  testWidgets(
      'original AuthPage cancellation keeps latest click; successful unlock consumes it once',
      (tester) async {
    final previous = LocalAuthPlatform.instance;
    final auth = _Auth();
    LocalAuthPlatform.instance = auth;
    addTearDown(() => LocalAuthPlatform.instance = previous);
    await tester.runAsync(() async {
      await mount(tester);
      appdata.settings[13] = '1';
      AuthPage.initial = false;
      WidgetsBinding.instance
          .handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      unawaited(App.globalTo(() => const AuthPage()));
      await drive(tester, () => auth.calls == 1 && AuthPage.lock);
      platform.click(1, first.id);
      platform.click(2, second.id);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      await tester.pump(const Duration(milliseconds: 400));
      expect(platform.pending!.identity.target, second.id);
      expect(ComicReadingPage.active, isNull);
      auth.result = true;
      await tester.tap(find.byType(AuthPage));
      await drive(
          tester, () => ComicReadingPage.active?.readingData.id == second.id);
      expect(AuthPage.lock, isFalse);
      expect(find.byType(AuthPage), findsNothing);
      final page = ComicReadingPage.active;
      controller.readinessChanged();
      await drive(tester, () => platform.pending == null);
      expect(ComicReadingPage.active, same(page));
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    });
  });

  testWidgets(
      'cold original auth unlock mounts MainPage before opening the pending reader',
      (tester) async {
    final previous = LocalAuthPlatform.instance;
    final auth = _Auth();
    LocalAuthPlatform.instance = auth;
    addTearDown(() => LocalAuthPlatform.instance = previous);
    await tester.runAsync(() async {
      SharedPreferences.setMockInitialValues({});
      appdata.settings[13] = '1';
      appdata.settings[2] = '0';
      appdata.settings[23] = '0';
      appdata.settings[61] = '0';
      AuthPage.initial = true;
      WidgetsBinding.instance
          .handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      platform.click(1, first.id);
      await tester.pumpWidget(MaterialApp(
          navigatorKey: App.navigatorKey,
          navigatorObservers: [navigation.observer],
          builder: (_, child) => OverlayWidget(child!),
          onGenerateRoute: (_) =>
              AppPageRoute(builder: (_) => const AuthPage())));
      controller.start();
      await drive(tester, () => auth.calls == 1 && AuthPage.lock);
      expect(platform.pending, isNotNull);
      expect(ComicReadingPage.active, isNull);
      auth.result = true;
      await tester.tap(find.byType(AuthPage));
      await drive(
          tester, () => ComicReadingPage.active?.readingData.id == first.id);
      expect(find.byType(MainPage), findsOneWidget);
      expect(AuthPage.lock, isFalse);
      expect(platform.pending, isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    });
  });

  testWidgets(
      'a newer click during old-reader exit prevents the prepared book from opening',
      (tester) async {
    await tester.runAsync(() async {
      await mount(tester);
      final oldPage = ComicReadingPage(first, 3, 1);
      unawaited(App.globalTo(() => oldPage));
      await drive(tester,
          () => ComicReadingPage.active == oldPage && navigation.isReady);
      platform.click(1, second.id);
      await drive(tester,
          () => oldPage.route?.animation?.status == AnimationStatus.reverse);
      platform.click(2, first.id);
      await drive(
          tester,
          () =>
              ComicReadingPage.active != oldPage &&
              ComicReadingPage.active?.readingData.id == first.id);
      expect(await oldPage.exited, isTrue);
      expect(ComicReadingPage.active!.initialPage, 3);
      expect(StateController.find<ComicReadingPageLogic>().isDisposed, isFalse);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    });
  });
}
