/// Stable numeric identifiers for sources whose keys were historically stored
/// using Dart's process dependent [String.hashCode].
const hanimeSourceId = 101;
const missavSourceId = 102;
const rule34videoSourceId = 103;
const jableSourceId = 104;
const iwaraSourceId = 105;

const videoSourceKeys = <String>{
  'hanime',
  'missav',
  'rule34video',
  'jable',
  'iwara',
};

int? stableSourceId(String sourceKey) => switch (sourceKey) {
      'hanime' => hanimeSourceId,
      'missav' => missavSourceId,
      'rule34video' => rule34videoSourceId,
      'jable' => jableSourceId,
      'iwara' => iwaraSourceId,
      _ => null,
    };

int sourceIdForKey(String sourceKey) =>
    stableSourceId(sourceKey) ?? sourceKey.hashCode;

bool sourceIdMatches(int id, String sourceKey) {
  final stable = stableSourceId(sourceKey);
  return id == stable || id == sourceKey.hashCode;
}

String? sourceKeyForId(int id) {
  for (final key in videoSourceKeys) {
    if (sourceIdMatches(id, key)) return key;
  }
  return null;
}

/// Values written by versions before stable IDs were introduced.
int legacySourceId(String sourceKey) => sourceKey.hashCode;
