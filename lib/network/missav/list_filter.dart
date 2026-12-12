import 'models.dart';

enum MissAvDurationFilter {
  all('全部时长'),
  short('30 分钟以内'),
  medium('30-60 分钟'),
  long('60-120 分钟'),
  extraLong('120 分钟以上'),
  unknown('时长未知');

  const MissAvDurationFilter(this.label);
  final String label;

  bool matches(MissAvVideoBrief video) {
    if (this == all) return true;
    final seconds = durationSeconds(video.duration);
    if (seconds == null) return this == unknown;
    return switch (this) {
      short => seconds <= 1800,
      medium => seconds > 1800 && seconds <= 3600,
      long => seconds > 3600 && seconds <= 7200,
      extraLong => seconds > 7200,
      _ => false,
    };
  }

  static int? durationSeconds(String text) {
    final value = text.trim();
    if (RegExp(r'^\d{1,6}$').hasMatch(value)) {
      final seconds = int.parse(value);
      return seconds > 0 ? seconds : null;
    }
    if (!RegExp(r'^\d{1,3}:\d{2}(?::\d{2})?$').hasMatch(value)) return null;
    final parts = value.split(':').map(int.parse).toList();
    if (parts.last > 59 || parts.length == 3 && parts[1] > 59) return null;
    final seconds = parts.length == 3
        ? parts[0] * 3600 + parts[1] * 60 + parts[2]
        : parts[0] * 60 + parts[1];
    return seconds > 0 ? seconds : null;
  }
}

enum MissAvPlaybackFilter {
  all('全部播放记录'),
  played('有播放记录'),
  unplayed('无播放记录');

  const MissAvPlaybackFilter(this.label);
  final String label;

  bool matches(bool hasPlayed) => switch (this) {
        all => true,
        played => hasPlayed,
        unplayed => !hasPlayed,
      };
}
