import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/history_widget.dart';
import 'package:pica_comic/foundation/history_widget_launch.dart';

const _session = 'bb1fbbbd-3461-466c-b1af-696cc9024f64';

Map<String, dynamic> _event({
  String id = '$_session/1',
  int type = 5,
  String? source = 'nhentai',
  String target = '674565',
}) =>
    {
      'eventId': id,
      'identity': {'type': type, 'sourceKey': source, 'target': target},
    };

void main() {
  test('launch preserves only typed identity and a native event ID', () {
    final event = HistoryWidgetLaunch.fromMap(_event());
    expect(event.eventId, '$_session/1');
    expect(event.sessionId, _session);
    expect(event.sequence, 1);
    expect(event.identity,
        HistoryWidgetIdentity(type: 5, sourceKey: 'nhentai', target: '674565'));
    expect(event.toMap(), _event());
    expect(HistoryWidgetLaunch.decode(event.encode()).toMap(), _event());
  });

  test('all builtin, local and unresolved custom identities remain typed', () {
    final sources = {
      -1: 'local-folder',
      0: 'picacg',
      1: 'ehentai',
      2: 'jm',
      3: 'hitomi',
      4: 'htmanga',
      5: 'nhentai',
      42: 'custom-source',
      43: null,
    };
    for (final entry in sources.entries) {
      final event = HistoryWidgetLaunch.fromMap(
          _event(type: entry.key, source: entry.value));
      expect(event.identity.type, entry.key);
      expect(event.identity.sourceKey, entry.value);
    }
  });

  test('event IDs reject wrong types, noncanonical and overflowing sequences',
      () {
    for (final id in [
      null,
      1,
      '',
      '1',
      '$_session/0',
      '$_session/-1',
      '$_session/01',
      '$_session/1.0',
      '$_session/9223372036854775808',
      '$_session/1\n',
      '${_session.toUpperCase()}/1',
      '${List.filled(1000, 'a').join()}/1',
    ]) {
      expect(() => HistoryWidgetLaunch.fromMap(_event()..['eventId'] = id),
          throwsFormatException);
    }
    expect(
        HistoryWidgetLaunch.fromMap(_event(id: '$_session/9223372036854775807'))
            .sequence,
        9223372036854775807);
  });

  test('launch protocol rejects progress, credentials and arbitrary metadata',
      () {
    for (final field in ['page', 'episode', 'cookie', 'url', 'title']) {
      expect(() => HistoryWidgetLaunch.fromMap(_event()..[field] = 'old'),
          throwsFormatException);
      final map = _event();
      (map['identity'] as Map<String, dynamic>)[field] = 'old';
      expect(() => HistoryWidgetLaunch.fromMap(map), throwsFormatException);
    }
    for (final field in ['eventId', 'identity']) {
      expect(() => HistoryWidgetLaunch.fromMap(_event()..remove(field)),
          throwsFormatException);
    }
    for (final field in ['type', 'sourceKey', 'target']) {
      final map = _event();
      (map['identity'] as Map<String, dynamic>).remove(field);
      expect(() => HistoryWidgetLaunch.fromMap(map), throwsFormatException);
    }
  });

  test('launch validates identity without coercion or truncation', () {
    for (final identity in [
      null,
      [],
      {'type': 5.0, 'sourceKey': 'nhentai', 'target': 'id'},
      {'type': '5', 'sourceKey': 'nhentai', 'target': 'id'},
      {'type': 5, 'sourceKey': 'jm', 'target': 'id'},
      {'type': 5, 'sourceKey': 'nhentai', 'target': ''},
      {'type': 5, 'sourceKey': 'nhentai', 'target': 'id\u0000'},
      {
        'type': 5,
        'sourceKey': 'nhentai',
        'target': List.filled(2049, 'a').join()
      },
      {'type': 42, 'sourceKey': 1, 'target': 'id'},
    ]) {
      expect(
          () => HistoryWidgetLaunch.fromMap(_event()..['identity'] = identity),
          throwsFormatException);
    }
  });

  test('JSON budget accommodates the full valid escaped identity', () {
    final target = List.filled(1024, '"\\').join();
    final map = _event(target: target);
    final encoded = jsonEncode(map);
    expect(utf8.encode(encoded).length, greaterThan(4096));
    expect(HistoryWidgetLaunch.decode(encoded).identity.target, target);
    expect(() => HistoryWidgetLaunch.decode('${jsonEncode(_event())} false'),
        throwsFormatException);
    for (final encoded in ['[]', 'null', '{}', '{broken', ' ' * 8193]) {
      expect(() => HistoryWidgetLaunch.decode(encoded), throwsFormatException);
    }
  });
}
