import 'dart:convert';

import 'history_widget.dart';

class HistoryWidgetLaunch {
  HistoryWidgetLaunch({required this.eventId, required this.identity}) {
    if (eventId.length > 56) {
      throw const FormatException('Invalid widget launch event ID');
    }
    final match = _eventId.firstMatch(eventId);
    final parsed = match == null ? null : int.tryParse(match.group(2)!);
    if (match == null || match.end != eventId.length || parsed == null) {
      throw const FormatException('Invalid widget launch event ID');
    }
    sessionId = match.group(1)!;
    sequence = parsed;
  }

  factory HistoryWidgetLaunch.fromMap(Map<dynamic, dynamic> map) {
    final identity = map['identity'];
    if (map.length != 2 ||
        map['eventId'] is! String ||
        identity is! Map ||
        identity.length != 3 ||
        !identity.containsKey('type') ||
        !identity.containsKey('sourceKey') ||
        !identity.containsKey('target')) {
      throw const FormatException('Invalid widget launch');
    }
    return HistoryWidgetLaunch(
      eventId: map['eventId'] as String,
      identity:
          HistoryWidgetIdentity.fromMap(Map<String, dynamic>.from(identity)),
    );
  }

  factory HistoryWidgetLaunch.decode(String encoded) {
    if (encoded.length > maxJsonBytes ||
        utf8.encode(encoded).length > maxJsonBytes) {
      throw const FormatException('Widget launch is too large');
    }
    final map = jsonDecode(encoded);
    if (map is! Map) throw const FormatException('Invalid widget launch');
    return HistoryWidgetLaunch.fromMap(map);
  }

  static const maxJsonBytes = 8 * 1024;
  static final _eventId = RegExp(
      r'^([a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12})/([1-9][0-9]{0,18})$');

  final String eventId;
  final HistoryWidgetIdentity identity;
  late final String sessionId;
  late final int sequence;

  Map<String, dynamic> toMap() =>
      {'eventId': eventId, 'identity': identity.toMap()};

  String encode() => jsonEncode(toMap());
}
