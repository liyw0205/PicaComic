import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:xml/xml.dart';

const _android = 'http://schemas.android.com/apk/res/android';
const _native = 'android/app/src/main/kotlin/com/github/pacalini/pica_comic';

String? _attribute(XmlElement element, String key) =>
    element.getAttribute(key, namespace: _android);

void main() {
  test(
      'download service is private dataSync in the original application process',
      () {
    final manifest = XmlDocument.parse(
        File('android/app/src/main/AndroidManifest.xml').readAsStringSync());
    final app = manifest.rootElement.getElement('application')!;
    final service = app.findElements('service').singleWhere((element) =>
        _attribute(element, 'name') == '.DownloadForegroundService');
    expect(_attribute(service, 'exported'), 'false');
    expect(_attribute(service, 'foregroundServiceType'), 'dataSync');
    expect(_attribute(service, 'process'), isNull);
    expect(service.findElements('intent-filter'), isEmpty);
    final permissions = manifest
        .findAllElements('uses-permission')
        .map((element) => _attribute(element, 'name'))
        .toSet();
    expect(
        permissions,
        containsAll([
          'android.permission.FOREGROUND_SERVICE',
          'android.permission.FOREGROUND_SERVICE_DATA_SYNC',
        ]));
    expect(permissions, isNot(contains('android.permission.WAKE_LOCK')));
    expect(permissions,
        isNot(contains('android.permission.RECEIVE_BOOT_COMPLETED')));
  });

  test('native channel labels have Chinese defaults and matching English keys',
      () {
    Map<String, String> strings(String directory) => {
          for (final element in XmlDocument.parse(File(
                      'android/app/src/main/res/$directory/download_foreground.xml')
                  .readAsStringSync())
              .findAllElements('string'))
            element.getAttribute('name')!: element.innerText,
        };
    final chinese = strings('values');
    final english = strings('values-en');
    expect(chinese.keys.toSet(), english.keys.toSet());
    expect(chinese['download_foreground_channel'], '下载漫画');
    expect(chinese['download_foreground_description'], '显示下载进度');
    expect(english.values, everyElement(isNotEmpty));
    expect(english['download_foreground_channel'], 'Comic downloads');
    expect(english['download_foreground_description'], 'Download progress');
  });

  test(
      'source wiring captures private clicks before Flutter and uses engine ownership',
      () {
    final activity = File('$_native/MainActivity.kt').readAsStringSync();
    for (final entry in ['onCreate', 'onNewIntent']) {
      final begin = activity.indexOf('override fun $entry(');
      final end = activity.indexOf('override fun ', begin + 1);
      final method = activity.substring(begin, end);
      expect(method.indexOf('DownloadForegroundBridge.capture(intent)'),
          lessThan(method.indexOf('super.$entry(')));
    }
    expect(
        activity,
        contains(
            'flutterEngine.plugins.has(DownloadForegroundBridge::class.java)'));
    expect(activity,
        contains('flutterEngine.plugins.add(DownloadForegroundBridge())'));
    expect(activity,
        isNot(contains('DownloadForegroundRuntime.controller.close')));
    final bridge =
        File('$_native/DownloadForegroundBridge.kt').readAsStringSync();
    expect(bridge, contains('class DownloadForegroundBridge : FlutterPlugin'));
    expect(bridge, contains('onDetachedFromEngine'));
    expect(bridge, contains('controller.close(session)'));
    expect(bridge, contains('intent.action = null'));
    expect(bridge, contains('intent.data = null'));
    expect(
        bridge, contains('intent.replaceExtras(null as android.os.Bundle?)'));
  });

  test(
      'native transport and notification ownership match existing Dart endpoints',
      () {
    final bridge =
        File('$_native/DownloadForegroundBridge.kt').readAsStringSync();
    final platform =
        File('lib/tools/download_foreground_platform.dart').readAsStringSync();
    expect(bridge, contains('"pica_comic/download_foreground"'));
    expect(platform, contains("'pica_comic/download_foreground'"));
    final service =
        File('$_native/DownloadForegroundService.kt').readAsStringSync();
    final notifications =
        File('lib/tools/notification.dart').readAsStringSync();
    expect(service, contains('const val NOTIFICATION_ID = 72382'));
    expect(notifications, contains('final progressId = 72382'));
    expect(service, contains('return START_NOT_STICKY'));
    expect(service, contains('service?.canPublish == true'));
    expect(service, contains('if (!canPublish) return false'));
  });
}
