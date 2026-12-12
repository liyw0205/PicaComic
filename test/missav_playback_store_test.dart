import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/network/missav/models.dart';
import 'package:pica_comic/network/missav/playback_store.dart';

class _Source extends ComicSource {
  _Source() : super.named(name: 'MissAV', key: missavKey, filePath: 'built-in');

  @override
  Future<void> saveData() async {}
}

void main() {
  late _Source source;
  late List<ComicSource> previous;

  setUp(() {
    previous = ComicSource.sources;
    source = _Source();
    ComicSource.sources = [source];
  });

  tearDown(() => ComicSource.sources = previous);

  test('checkpoint and playback preferences survive serialization', () async {
    final store = MissAvPlaybackStore(source);
    await store.saveCheckpoint('ssis-001', 123400, 900000);
    await store.savePreferences(const MissAvPlaybackPreferences(
        speed: 1.5,
        quality: 720,
        fullscreenOrientation: 'portrait',
        subtitleOffsetMs: -1500,
        subtitleFontSize: 32));
    source.data = jsonDecode(jsonEncode(source.data));

    final restored = MissAvPlaybackStore(source);
    expect(restored.readCheckpoint('ssis-001')!.positionMs, 123400);
    expect(restored.readPreferences().speed, 1.5);
    expect(restored.readPreferences().quality, 720);
    expect(restored.readPreferences().fullscreenOrientation, 'portrait');
    expect(restored.readPreferences().subtitleOffsetMs, -1500);
    expect(restored.readPreferences().subtitleFontSize, 32);
  });

  test('legacy and malformed subtitle preferences use bounded defaults', () {
    final store = MissAvPlaybackStore(source);
    source.data[MissAvPlaybackStore.preferencesKey] = {'version': 1};
    expect(store.readPreferences().subtitleOffsetMs, 0);
    expect(store.readPreferences().subtitleFontSize, 24);
    for (final values in [
      [-90000, 1, -60000, 12],
      [90000, 100, 60000, 64],
      ['bad', null, 0, 24],
    ]) {
      source.data[MissAvPlaybackStore.preferencesKey] = {
        'version': 1,
        'subtitleOffsetMs': values[0],
        'subtitleFontSize': values[1],
      };
      expect(store.readPreferences().subtitleOffsetMs, values[2]);
      expect(store.readPreferences().subtitleFontSize, values[3]);
    }
  });

  test('invalid subtitle settings cannot overwrite valid preferences',
      () async {
    final store = MissAvPlaybackStore(source);
    await store.savePreferences(const MissAvPlaybackPreferences(
        subtitleOffsetMs: 1500, subtitleFontSize: 32));
    for (final invalid in const [
      MissAvPlaybackPreferences(subtitleOffsetMs: -60001),
      MissAvPlaybackPreferences(subtitleOffsetMs: 60001),
      MissAvPlaybackPreferences(subtitleFontSize: 11),
      MissAvPlaybackPreferences(subtitleFontSize: 65),
    ]) {
      await store.savePreferences(invalid);
      expect(store.readPreferences().subtitleOffsetMs, 1500);
      expect(store.readPreferences().subtitleFontSize, 32);
    }
    await store.savePreferences(const MissAvPlaybackPreferences(
        subtitleOffsetMs: -60000, subtitleFontSize: 12));
    expect(store.readPreferences().subtitleOffsetMs, -60000);
    expect(store.readPreferences().subtitleFontSize, 12);
    await store.savePreferences(const MissAvPlaybackPreferences(
        subtitleOffsetMs: 60000, subtitleFontSize: 64));
    expect(store.readPreferences().subtitleOffsetMs, 60000);
    expect(store.readPreferences().subtitleFontSize, 64);
  });

  test('invalid orientation falls back and cannot overwrite preferences',
      () async {
    source.data[MissAvPlaybackStore.preferencesKey] = {
      'version': 1,
      'orientation': 'unknown'
    };
    final store = MissAvPlaybackStore(source);
    expect(store.readPreferences().fullscreenOrientation, 'landscape');
    await store.savePreferences(
        const MissAvPlaybackPreferences(fullscreenOrientation: 'portrait'));
    await store.savePreferences(
        const MissAvPlaybackPreferences(fullscreenOrientation: 'unknown'));
    expect(store.readPreferences().fullscreenOrientation, 'portrait');
  });

  test('resume prompt excludes short, near-end, old and invalid checkpoints',
      () {
    final now = DateTime.now();
    expect(
        MissAvPlaybackCheckpoint(15000, 300000, now.millisecondsSinceEpoch)
            .canResume(now: now),
        isFalse);
    expect(
        MissAvPlaybackCheckpoint(280000, 300000, now.millisecondsSinceEpoch)
            .canResume(now: now),
        isFalse);
    expect(
        MissAvPlaybackCheckpoint(60000, 300000,
                now.subtract(const Duration(days: 31)).millisecondsSinceEpoch)
            .canResume(now: now),
        isFalse);
    expect(
        MissAvPlaybackCheckpoint(60000, 300000, now.millisecondsSinceEpoch)
            .canResume(now: now),
        isTrue);
  });

  test('replaced source prevents late playback writes', () async {
    final store = MissAvPlaybackStore(source);
    ComicSource.sources = [];
    await store.saveCheckpoint('ssis-001', 100, 900);
    await store.savePreferences(
        const MissAvPlaybackPreferences(speed: 2, quality: 1080));
    expect(source.data.containsKey(MissAvPlaybackStore.checkpointKey), isFalse);
    expect(
        source.data.containsKey(MissAvPlaybackStore.preferencesKey), isFalse);
  });
}
