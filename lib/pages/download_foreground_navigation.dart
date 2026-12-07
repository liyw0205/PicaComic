import 'dart:async';

import 'package:flutter/material.dart';

import '../components/components.dart';
import '../foundation/app.dart';
import '../foundation/app_page_route.dart';
import 'downloading_page.dart';
import 'reader/history_widget_navigation.dart';

class DownloadForegroundNavigation {
  DownloadForegroundNavigation(this._navigation);

  final HistoryWidgetNavigation _navigation;

  bool get _alreadyOpen {
    final top = _navigation.observer.routes.lastOrNull;
    return top is PopUpWidget && top.widget is DownloadingPage ||
        top is AppPageRoute && top.label == 'DownloadingPage';
  }

  bool get isReady {
    if (!_navigation.isAllowed) return false;
    if (!_alreadyOpen) return _navigation.isReady;
    final top = _navigation.observer.routes.last;
    return _navigation.observer.retiring == 0 &&
        top is TransitionRoute &&
        top.animation?.status == AnimationStatus.completed &&
        top.navigator?.userGestureInProgress != true;
  }

  Future<bool> open() async {
    if (!isReady) return false;
    if (!_alreadyOpen) {
      unawaited(showPopUpWidget(App.globalContext!, const DownloadingPage()));
      await WidgetsBinding.instance.endOfFrame;
    }
    return true;
  }
}
