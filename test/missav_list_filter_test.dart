import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/network/missav/list_filter.dart';
import 'package:pica_comic/network/missav/models.dart';

void main() {
  test('duration parser accepts list clocks and numeric metadata seconds', () {
    for (final entry in {
      '20:00': 1200,
      '120:00': 7200,
      '02:30:00': 9000,
      ' 1:00:01 ': 3601,
      '1800': 1800
    }.entries) {
      expect(MissAvDurationFilter.durationSeconds(entry.key), entry.value);
    }
    for (final invalid in [
      '',
      '0',
      '00:00',
      '01:60',
      '1:60:00',
      '1:00:00junk',
      '-10',
      '3.2',
      '60 min',
      '9999999'
    ]) {
      expect(MissAvDurationFilter.durationSeconds(invalid), isNull,
          reason: invalid);
    }
  });

  test('duration ranges partition known values and keep unknowns explicit', () {
    for (final entry in {
      '1800': MissAvDurationFilter.short,
      '1801': MissAvDurationFilter.medium,
      '3600': MissAvDurationFilter.medium,
      '3601': MissAvDurationFilter.long,
      '7200': MissAvDurationFilter.long,
      '7201': MissAvDurationFilter.extraLong,
      '': MissAvDurationFilter.unknown,
    }.entries) {
      final video = MissAvVideoBrief(
          id: 'ssis-001', title: '', cover: '', duration: entry.key);
      expect(MissAvDurationFilter.all.matches(video), isTrue);
      expect(
          MissAvDurationFilter.values.where((value) =>
              value != MissAvDurationFilter.all && value.matches(video)),
          [entry.value]);
    }
  });

  test('local playback modes partition recorded and unrecorded videos', () {
    for (final played in [false, true]) {
      expect(MissAvPlaybackFilter.all.matches(played), isTrue);
      expect(MissAvPlaybackFilter.played.matches(played), played);
      expect(MissAvPlaybackFilter.unplayed.matches(played), !played);
    }
  });
}
