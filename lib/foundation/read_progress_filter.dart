import 'package:flutter/foundation.dart';

import '../base.dart';
import '../network/base_comic.dart';
import '../network/hitomi_network/hitomi_models.dart';
import 'data_maintenance.dart';
import 'history.dart';
import 'read_progress_filter_settings.dart';
import 'reader_settings.dart';

export 'read_progress_filter_settings.dart';

class ReadProgressFilter {
  ReadProgressFilter._();
  static final instance = ReadProgressFilter._();
  static const _singleChapterSources = {'ehentai', 'hitomi', 'nhentai'};

  final Listenable changes = Listenable.merge(
      [ReaderSettings.instance, HistoryManager.readingChanges]);

  ReadProgressFilterSettings get settings {
    try {
      return ReadProgressFilterSettings.decode(
          appdata.settings.elementAtOrNull(ReadProgressFilterSettings.index) ??
              '');
    } on FormatException {
      return const ReadProgressFilterSettings();
    }
  }

  Future<void> save(ReadProgressFilterSettings value) =>
      DataMaintenance.run(() async {
        final next = value.encode();
        ReadProgressFilterSettings.decode(next);
        final data = appdata;
        final previous = data.settings[ReadProgressFilterSettings.index];
        if (previous == next) return;
        data.settings[ReadProgressFilterSettings.index] = next;
        try {
          await data.updateSettings(false);
        } catch (_) {
          data.settings[ReadProgressFilterSettings.index] = previous;
          rethrow;
        }
      });

  List<T> filter<T extends BaseComic>(List<T> comics, String sourceKey) {
    final value = settings;
    if (!value.enabled ||
        !_singleChapterSources.contains(sourceKey) ||
        comics.isEmpty) {
      return comics;
    }
    String identity(T comic) => sourceKey == 'hitomi'
        ? hitomiGalleryIdFromTarget(comic.id) ?? comic.id
        : comic.id;
    final progress =
        HistoryManager().readProgressFor(sourceKey, comics.map(identity));
    return comics.where((comic) {
      final position = progress[identity(comic)];
      if (position == null) return true;
      return BigInt.from(position.page) * BigInt.from(100) <
          BigInt.from(position.total) * BigInt.from(value.threshold);
    }).toList();
  }
}
