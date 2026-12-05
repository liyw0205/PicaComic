import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/history_widget.dart';
import 'package:xml/xml.dart';

const _android = 'http://schemas.android.com/apk/res/android';
const _resources = 'android/app/src/main/res';

XmlDocument _xml(String name) =>
    XmlDocument.parse(File(name).readAsStringSync());
String? _attribute(XmlElement element, String name) =>
    element.getAttribute(name, namespace: _android);

void main() {
  test('native fixture exactly matches the Dart writer, including all builtins',
      () {
    final snapshot = HistoryWidgetSnapshot(
      updatedAt: DateTime.utc(2026, 12, 5),
      entries: List.generate(
        6,
        (type) => HistoryWidgetEntry.fromHistory(History(
          HistoryType(type),
          DateTime.fromMillisecondsSinceEpoch(1),
          'Title 中文',
          'Private subtitle',
          'https://cover.invalid/?token=private',
          3,
          17,
          'read-$type',
          {1, 2, 3},
          50,
        )),
      ),
    );
    final fixture =
        File('test/history_widget_native/snapshot.json').readAsStringSync();
    expect(HistoryWidgetSnapshot.decode(fixture).encode(), snapshot.encode());
    expect(fixture, isNot(contains('private')));
    expect(fixture, isNot(contains('Private subtitle')));
  });

  test('provider and collection service remain private and in the same process',
      () {
    final app = _xml('android/app/src/main/AndroidManifest.xml')
        .rootElement
        .getElement('application')!;
    final receiver = app.findElements('receiver').singleWhere(
        (element) => _attribute(element, 'name') == '.HistoryWidget');
    expect(_attribute(receiver, 'exported'), 'false');
    expect(_attribute(receiver, 'process'), isNull);
    final meta = receiver.getElement('meta-data')!;
    expect(_attribute(meta, 'name'), 'android.appwidget.provider');
    expect(_attribute(meta, 'resource'), '@xml/history_widget_info');
    expect(receiver.findAllElements('action').map((e) => _attribute(e, 'name')),
        ['android.appwidget.action.APPWIDGET_UPDATE']);
    final service = app.findElements('service').singleWhere(
        (element) => _attribute(element, 'name') == '.HistoryWidgetService');
    expect(_attribute(service, 'exported'), 'false');
    expect(_attribute(service, 'process'), isNull);
    expect(_attribute(service, 'permission'),
        'android.permission.BIND_REMOTEVIEWS');
  });

  test('widget is resizable with a nonpolling launcher entry and real layout',
      () {
    final info = _xml('$_resources/xml/history_widget_info.xml').rootElement;
    expect(_attribute(info, 'initialLayout'), '@layout/history_widget');
    expect(_attribute(info, 'previewLayout'), '@layout/history_widget');
    expect(_attribute(info, 'updatePeriodMillis'), '0');
    expect(_attribute(info, 'resizeMode'), 'horizontal|vertical');
    expect(_attribute(info, 'widgetCategory'), 'home_screen');
    expect(_attribute(info, 'minResizeWidth'), '180dp');
    expect(_attribute(info, 'minResizeHeight'), '100dp');
    expect(File('$_resources/layout/history_widget.xml').existsSync(), isTrue);
  });

  test('layouts use supported RemoteViews classes and required view IDs', () {
    final elements = [
      for (final name in ['history_widget', 'history_widget_item'])
        ..._xml('$_resources/layout/$name.xml')
            .descendants
            .whereType<XmlElement>(),
    ];
    expect(
        elements.every((element) => const {
              'LinearLayout',
              'FrameLayout',
              'TextView',
              'ImageView',
              'ListView',
            }.contains(element.name.local)),
        isTrue);
    final ids = elements.map((e) => _attribute(e, 'id')).whereType<String>();
    expect(ids.toSet().length, ids.length);
    expect(ids.toSet(), {
      '@+id/history_widget_header',
      '@+id/history_widget_list',
      '@+id/history_widget_empty',
      '@+id/history_widget_item',
      '@+id/history_widget_cover',
      '@+id/history_widget_title',
      '@+id/history_widget_source',
    });
  });

  test('rows grow with system text size while covers keep fixed bounds', () {
    final item = _xml('$_resources/layout/history_widget_item.xml');
    expect(_attribute(item.rootElement, 'layout_height'), 'wrap_content');
    final text = item.findAllElements('TextView').toList();
    expect(text.map((e) => _attribute(e, 'layout_height')),
        everyElement('wrap_content'));
    expect(text.map((e) => _attribute(e, 'ellipsize')), everyElement('end'));
    expect(text.map((e) => _attribute(e, 'maxLines')), ['2', '1']);
    expect(text.map((e) => _attribute(e, 'textSize')),
        everyElement(endsWith('sp')));
    final cover = item.findAllElements('ImageView').single;
    expect(_attribute(cover, 'layout_width'), '44dp');
    expect(_attribute(cover, 'layout_height'), '62dp');
  });

  test('night colors override every widget color without losing labels', () {
    final day = _xml('$_resources/values/history_widget.xml');
    final night = _xml('$_resources/values-night/history_widget.xml');
    expect(
        day.findAllElements('color').map((e) => e.getAttribute('name')).toSet(),
        night
            .findAllElements('color')
            .map((e) => e.getAttribute('name'))
            .toSet());
    final strings = day.findAllElements('string').map((e) => e.innerText);
    expect(strings, everyElement(isNotEmpty));
    expect(strings.length, 2);
  });
}
