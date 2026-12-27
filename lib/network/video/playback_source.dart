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

extension VideoStreamSelection on Iterable<VideoStream> {
  /// Orders streams from highest to lowest usable quality while preserving
  /// the original order for streams with the same parsed height.
  List<VideoStream> byQuality() {
    final result = toList();
    result.sort((a, b) => b.height.compareTo(a.height));
    return result;
  }

  VideoStream? best({String? preferredLabel}) {
    if (preferredLabel != null) {
      for (final stream in this) {
        if (stream.label == preferredLabel) return stream;
      }
    }
    return isEmpty ? null : byQuality().first;
  }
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

/// A real, source-ordered episode. Recommendations are not episodes.
class VideoEpisode {
  const VideoEpisode(
      {required this.id, required this.title, this.cover, this.subtitle});

  final String id;
  final String title;
  final String? cover;
  final String? subtitle;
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

extension VideoPlaybackSourceRetry on VideoPlaybackSource {
  Future<Res<PlayableVideo>> getVideoWithRetry(String id,
      {CancelToken? cancelToken, int retries = 1}) async {
    if (retries < 0) throw ArgumentError.value(retries, 'retries');
    var attempt = 0;
    while (true) {
      final result = await getVideo(id, cancelToken: cancelToken);
      if (result.success ||
          cancelToken?.isCancelled == true ||
          attempt >= retries) {
        return result;
      }
      attempt++;
    }
  }
}
