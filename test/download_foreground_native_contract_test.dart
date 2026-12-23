import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:xml/xml.dart';

const _android = 'http://schemas.android.com/apk/res/android';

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
    expect(permissions,
        isNot(contains('android.permission.RECEIVE_BOOT_COMPLETED')));
  });

  test('MCP foreground service is private and owns the debug wake lock', () {
    final manifest = XmlDocument.parse(
        File('android/app/src/main/AndroidManifest.xml').readAsStringSync());
    final app = manifest.rootElement.getElement('application')!;
    final service = app.findElements('service').singleWhere(
        (element) => _attribute(element, 'name') == '.McpDebugService');
    expect(_attribute(service, 'exported'), 'false');
    expect(_attribute(service, 'foregroundServiceType'), 'dataSync|specialUse');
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
          'android.permission.FOREGROUND_SERVICE_SPECIAL_USE',
          'android.permission.WAKE_LOCK',
        ]));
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
}
