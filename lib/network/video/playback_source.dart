import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/network/res.dart';

class VideoStream {
  const VideoStream(this.label, this.url);

  final String label;
  final String url;

  int get height {
    final match = RegExp(r'(\d+)\s*([kKpP]?)').firstMatch(label);
    if (match == null) return 0;
    final number = int.parse(match[1]!);
    if (match[2]!.toLowerCase() != 'k') return number;
    return number == 2 ? 1440 : number * 540;
  }

  Map<String, dynamic> toJson() => {'label': label, 'url': url};

  VideoStream.fromJson(Map<String, dynamic> json)
      : label = json['label'] as String,
        url = json['url'] as String;
}

class VideoTimeline {
  const VideoTimeline(this.urlTemplate, this.interval, this.count);

  final String urlTemplate;
  final int interval;
  final int count;

  String? at(Duration position) {
    if (interval <= 0 || count <= 0 || position.isNegative) return null;
    final index = (position.inSeconds ~/ interval + 1).clamp(1, count);
    return urlTemplate.replaceAll('{time}', '$index');
  }
}

abstract interface class PlayableVideo implements HistoryMixin {
  String get id;
  String get sourceKey;
  String get poster;
  String get publicUrl;
  Map<String, String> get imageHeaders;
  List<VideoStream> get sources;
  VideoTimeline? get timeline;
}

abstract interface class VideoPlaybackSource {
  bool get isAvailable;
  Listenable? get availabilityChanges;
  String get referer;
  bool acceptsVideoId(String id);
  String playbackIdentity(String id);
  Future<Res<PlayableVideo>> getVideo(String id, {CancelToken? cancelToken});
}
