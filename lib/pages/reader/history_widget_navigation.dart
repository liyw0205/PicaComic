import 'dart:async';
import 'dart:collection';

import 'package:flutter/material.dart';

import '../../base.dart';
import '../../components/components.dart';
import '../../foundation/app.dart';
import '../../foundation/app_page_route.dart';
import '../../foundation/data_maintenance.dart';
import '../../foundation/history.dart';
import '../../foundation/history_widget.dart';
import '../../foundation/history_widget_launch_controller.dart';
import '../../network/hitomi_network/hitomi_models.dart';
import '../auth_page.dart';
import '../comic_page.dart';
import '../local_library_page.dart';
import '../main_page.dart';
import '../rule34video/player_page.dart';
import '../rule34video/video_page.dart';
import 'comic_reading_page.dart';
import 'history_widget_reader.dart';

class HistoryWidgetRootObserver extends NaviObserver {
  int retiring = 0;
  bool _closed = false;
  final Map<TransitionRoute<dynamic>, AnimationStatusListener> _animations = {};

  void _watch(Route<dynamic> route) {
    if (route is! TransitionRoute<dynamic> || route.animation == null) return;
    void changed(AnimationStatus _) => notifyListeners();
    _animations[route] = changed;
    route.animation!.addStatusListener(changed);
  }

  void _retire(Route<dynamic> route) {
    if (route is! TransitionRoute<dynamic>) return;
    final listener = _animations.remove(route);
    if (listener != null) route.animation?.removeStatusListener(listener);
    retiring++;
    unawaited(route.completed.then((_) async {
      await WidgetsBinding.instance.endOfFrame;
      retiring--;
      if (!_closed) notifyListeners();
    }));
  }

  @override
  void didPush(Route route, Route? previousRoute) {
    _watch(route);
    super.didPush(route, previousRoute);
  }

  @override
  void didPop(Route route, Route? previousRoute) {
    _retire(route);
    super.didPop(route, previousRoute);
  }

  @override
  void didRemove(Route route, Route? previousRoute) {
    _retire(route);
    super.didRemove(route, previousRoute);
  }

  @override
  void didReplace({Route? newRoute, Route? oldRoute}) {
    if (oldRoute != null) _retire(oldRoute);
    if (newRoute != null) _watch(newRoute);
    final ordered = routes.toList();
    final index = oldRoute == null ? -1 : ordered.indexOf(oldRoute);
    if (index < 0) {
      if (newRoute != null) ordered.add(newRoute);
    } else if (newRoute == null) {
      ordered.removeAt(index);
    } else {
      ordered[index] = newRoute;
    }
    routes = Queue.of(ordered);
    notifyListeners();
  }

  void close() {
    _closed = true;
    for (final entry in _animations.entries) {
      entry.key.animation?.removeStatusListener(entry.value);
    }
    _animations.clear();
  }
}

class HistoryWidgetNavigation {
  HistoryWidgetNavigation({HistoryWidgetReader? reader})
      : _reader = reader ?? HistoryWidgetReader();

  final HistoryWidgetRootObserver observer = HistoryWidgetRootObserver();
  final HistoryWidgetReader _reader;
  NaviObserver? _inner;
  Animation<double>? _innerAnimation;
  bool _closed = false;
  bool _scheduled = false;
  bool _foreground = true;
  VoidCallback? onReadinessChanged;

  bool get isAllowed =>
      !_closed &&
      _foreground &&
      appdata.firstUse[3] == '1' &&
      (appdata.settings[13] != '1' || !AuthPage.lock) &&
      App.navigatorKey.currentState != null &&
      App.mainNavigatorKey?.currentState != null;

  bool get isReady {
    if (!isAllowed || observer.retiring != 0 || observer.routes.isEmpty) {
      return false;
    }
    final top = observer.routes.last;
    if (top is! AppPageRoute ||
        top.label == 'AuthPage' ||
        top.label == 'WelcomePage' ||
        top.animation?.status != AnimationStatus.completed ||
        top.navigator?.userGestureInProgress == true) {
      return false;
    }
    final active = ComicReadingPage.active;
    final video = R34PlayerPageState.active;
    final innerTop = _inner?.routes.lastOrNull;
    return (innerTop is! TransitionRoute ||
            innerTop.animation?.status == AnimationStatus.completed) &&
        (video != null
            ? video.route?.isCurrent == true
            : active == null || active.route?.isCurrent == true);
  }

  void start() {
    _foreground = WidgetsBinding.instance.lifecycleState == null ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    observer.addListener(_changed);
    _changed();
  }

  void lifecycleChanged(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    onReadinessChanged?.call();
  }

  void _changed() {
    if (_closed || _scheduled) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (_closed) return;
      final context = App.mainNavigatorKey?.currentContext;
      final main = context?.findAncestorStateOfType<MainPageState>();
      final inner = main?.navigationObserver;
      if (!identical(inner, _inner)) {
        _inner?.removeListener(_changed);
        _inner = inner;
        _inner?.addListener(_changed);
      }
      final top = _inner?.routes.lastOrNull;
      final animation = top is TransitionRoute<dynamic> ? top.animation : null;
      if (!identical(animation, _innerAnimation)) {
        _innerAnimation?.removeStatusListener(_innerAnimationChanged);
        _innerAnimation = animation;
        _innerAnimation?.addStatusListener(_innerAnimationChanged);
      }
      onReadinessChanged?.call();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _innerAnimationChanged(AnimationStatus _) => _changed();

  bool _sameBook(ComicReadingPage page, HistoryWidgetIdentity identity) {
    final history = page.history;
    if (history == null) return false;
    final actual = HistoryWidgetEntry.fromHistory(history).identity;
    return actual == identity ||
        actual.type == 3 &&
            identity.type == 3 &&
            hitomiGalleryIdFromTarget(actual.target) != null &&
            hitomiGalleryIdFromTarget(actual.target) ==
                hitomiGalleryIdFromTarget(identity.target);
  }

  Future<void> open(HistoryWidgetLaunchWork work) async {
    final identity = work.launch.identity;
    if (!await work.checkCurrent() || !isReady) return;
    final previous = ComicReadingPage.active;
    final previousVideo = R34PlayerPageState.active;
    if (previousVideo != null &&
        identity.sourceKey == previousVideo.sourceKey &&
        identity.videoId?.split('/').first ==
            previousVideo.videoId.split('/').first) {
      return;
    }
    if (previousVideo == null &&
        previous != null &&
        _sameBook(previous, identity)) {
      return;
    }
    final result =
        await _reader.prepare(identity, isCurrent: () => work.isCurrent);
    if (!await work.checkCurrent()) {
      if (!result.error) result.data.close();
      return;
    }
    if (result.error) {
      showToast(message: result.errorMessageWithoutNull);
      return;
    }
    final session = result.data;
    try {
      if (!session.isCurrent ||
          !isReady ||
          !identical(ComicReadingPage.active, previous) ||
          !identical(R34PlayerPageState.active, previousVideo)) {
        return;
      }
      if (session.video == null && session.position() == null) {
        _details(identity);
        return;
      }
      if (previousVideo != null) {
        final saved = await previousVideo.saveForSwitch();
        if (!await work.checkCurrent() ||
            !session.isCurrent ||
            !isReady ||
            !identical(R34PlayerPageState.active, previousVideo) ||
            !identical(ComicReadingPage.active, previous)) {
          return;
        }
        if (!saved) {
          showToast(message: '播放记录保存失败');
          return;
        }
        final route = previousVideo.route;
        if (route == null || !route.isCurrent || route.navigator == null) {
          return;
        }
        await route.navigator!.maybePop();
        if (route.isCurrent) return;
        await route.completed;
        await WidgetsBinding.instance.endOfFrame;
        if (!await previousVideo.exited) {
          showToast(message: '播放记录保存失败');
          return;
        }
        if (!await work.checkCurrent() ||
            !session.isCurrent ||
            !isReady ||
            R34PlayerPageState.active != null ||
            !identical(ComicReadingPage.active, previous)) {
          return;
        }
      }
      if (previous != null) {
        // Save while the old reader is still usable; failed persistence must not close it.
        final saved = await previous.saveForSwitch();
        if (!await work.checkCurrent() ||
            !session.isCurrent ||
            !isReady ||
            !identical(ComicReadingPage.active, previous)) {
          return;
        }
        if (!saved) {
          showToast(message: '阅读位置保存失败，已保留当前阅读器');
          return;
        }
        final route = previous.route;
        if (route == null || !route.isCurrent || route.navigator == null) {
          return;
        }
        await route.navigator!.maybePop();
        if (route.isCurrent) return;
        await route.completed;
        await WidgetsBinding.instance.endOfFrame;
        if (!await previous.exited) {
          showToast(message: '阅读位置保存失败，请从历史记录继续');
          return;
        }
      }
      await DataMaintenance.waitForIdle();
      await WidgetsBinding.instance.endOfFrame;
      if (!await work.checkCurrent() ||
          !session.isCurrent ||
          !isReady ||
          R34PlayerPageState.active != null ||
          ComicReadingPage.active != null ||
          StateController.findOrNull<ComicReadingPageLogic>() != null) {
        return;
      }
      if (session.video != null) {
        final context = App.globalContext;
        if (context == null || !context.mounted) return;
        final opened = Completer<void>();
        final playing = openR34VideoPlayer(context, session.video!,
            downloaded: session.downloadedVideo,
            allowNetwork: session.videoNetwork?.isAvailable == true,
            network: session.videoNetwork,
            isCurrent: () async =>
                await work.checkCurrent() && session.isCurrent && isReady,
            onOpened: () => opened.complete());
        unawaited(playing.then<void>((_) {
          if (!opened.isCompleted) opened.complete();
        }, onError: (Object error, StackTrace stack) {
          if (!opened.isCompleted) opened.completeError(error, stack);
          showToast(message: '播放记录保存失败');
        }));
        await opened.future;
        return;
      }
      final position = session.position();
      if (position == null) {
        _details(identity);
        return;
      }
      final history = HistoryManager.cache!.findSync(identity.target)!;
      final page = ComicReadingPage(session.data, position.page, position.ep,
          history: history);
      unawaited(App.globalTo(() => page));
      await WidgetsBinding.instance.endOfFrame;
    } finally {
      session.close();
    }
  }

  void _details(HistoryWidgetIdentity identity) {
    showToast(message: '阅读位置不可用，请重新选择章节');
    unawaited(App.globalTo(() => identity.type == -1
        ? LocalBookPage(identity.target)
        : ComicPage(sourceKey: identity.sourceKey!, id: identity.target)));
  }

  void close() {
    if (_closed) return;
    _closed = true;
    onReadinessChanged = null;
    observer.removeListener(_changed);
    observer.close();
    _inner?.removeListener(_changed);
    _innerAnimation?.removeStatusListener(_innerAnimationChanged);
    _innerAnimation = null;
    _inner = null;
  }
}
