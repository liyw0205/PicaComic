import 'package:flutter/foundation.dart';

import '../base.dart';
import 'data_maintenance.dart';
import 'reader_settings_data.dart';

class ReaderSettings extends ChangeNotifier {
  static final instance = ReaderSettings();
  String? _raw;
  Map<String, Map<String, String>> _books = {};
  int _deferred = 0;
  bool _notificationPending = false;

  Map<String, Map<String, String>> get _overrides {
    final raw = appdata.settings[ReaderSettingsData.index];
    if (raw != _raw) {
      _books = ReaderSettingsData.decode(raw);
      _raw = raw;
    }
    return _books;
  }

  String get(int index, {String? source, String? book}) {
    if (!ReaderSettingsData.indices.contains(index)) {
      throw ArgumentError.value(index, 'index');
    }
    if (source != null && book != null) {
      final value = _overrides[ReaderSettingsData.identity(source, book)]
          ?[index.toString()];
      if (value != null) return value;
    }
    if (index == ReaderSettingsData.firstPageIndex &&
        appdata.settings[index].isEmpty) {
      return appdata.implicitData[1] == '1' ? '1' : '0';
    }
    return appdata.settings[index];
  }

  bool hasOverrides(String source, String book) =>
      _overrides.containsKey(ReaderSettingsData.identity(source, book));

  bool isOverridden(int index, String source, String book) =>
      _overrides[ReaderSettingsData.identity(source, book)]
          ?.containsKey(index.toString()) ??
      false;

  Future<void> save(int index, String value, {String? source, String? book}) =>
      DataMaintenance.run(() async {
        if (!ReaderSettingsData.valid(index, value) ||
            (source == null) != (book == null) ||
            source == '' ||
            book == '') {
          throw ArgumentError('Invalid reader setting');
        }
        final storage = source == null ? index : ReaderSettingsData.index;
        var next = value;
        if (source != null) {
          final books = {
            for (final entry in _overrides.entries)
              entry.key: Map<String, String>.from(entry.value),
          };
          final key = ReaderSettingsData.identity(source, book!);
          (books[key] ??= {})[index.toString()] = value;
          next = ReaderSettingsData.encode(books);
        }
        await _write(storage, next);
      });

  Future<void> reset(String source, String book) =>
      DataMaintenance.run(() async {
        final books = Map<String, Map<String, String>>.from(_overrides);
        books.remove(ReaderSettingsData.identity(source, book));
        await _write(
            ReaderSettingsData.index, ReaderSettingsData.encode(books));
      });

  Future<void> _write(int index, String value) async {
    final previous = appdata.settings[index];
    appdata.settings[index] = value;
    try {
      await appdata.updateSettings(false);
    } catch (_) {
      appdata.settings[index] = previous;
      rethrow;
    }
  }

  // A restore may write settings and then roll back another data category.
  // Readers must only rebuild after that transaction has settled.
  VoidCallback deferNotifications() {
    _deferred++;
    var resumed = false;
    return () {
      if (resumed) return;
      resumed = true;
      _deferred--;
      if (_deferred == 0 && _notificationPending) {
        _notificationPending = false;
        notifyListeners();
      }
    };
  }

  void restored() {
    if (_deferred > 0) {
      _notificationPending = true;
    } else {
      notifyListeners();
    }
  }
}
