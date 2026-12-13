import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/network/hanime/models.dart';
import 'rule34video_state.dart';

R34WatchStore? _store;
R34WatchStore get hanimeWatchStore {
  final path = '${App.dataPath}/hanime_playback.json';
  if (_store?.path != path) {
    _store = R34WatchStore(path, validateId: isHanimeId, identity: (id) => id);
  }
  return _store!;
}
