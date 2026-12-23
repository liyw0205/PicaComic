import 'package:pica_comic/base.dart';
import 'package:pica_comic/comic_source/comic_source.dart';

const _videoSourcePageEntriesVersion = 2;

/// Adds the source's page entries to the current settings without persisting.
///
/// Shared by the init migration and the in-app enable toggle so both paths
/// produce the same explore/category/favorite entries.
void addVideoSourcePageEntries(ComicSource source) {
  final explore = appdata.appSettings.explorePages
      .where((page) => page.trim().isNotEmpty)
      .toList();
  final categories = appdata.appSettings.categoryPages
      .where((key) => key.trim().isNotEmpty)
      .toList();
  final favorites = appdata.appSettings.networkFavorites
      .where((key) => key.trim().isNotEmpty)
      .toList();

  for (final page in source.explorePages) {
    if (!explore.contains(page.title)) explore.add(page.title);
  }
  if (source.categoryData != null &&
      !categories.contains(source.categoryData!.key)) {
    categories.add(source.categoryData!.key);
  }
  if (source.favoriteData != null &&
      !favorites.contains(source.favoriteData!.key)) {
    favorites.add(source.favoriteData!.key);
  }

  appdata.appSettings.explorePages = explore.toSet().toList();
  appdata.appSettings.categoryPages = categories.toSet().toList();
  appdata.appSettings.networkFavorites = favorites.toSet().toList();
}

/// Adds the default explore/category/favorite entries for a built-in video
/// source once. Video sources originally shipped without an explore entry, so
/// installs that already ran the first migration need version 2.
Future<void> ensureVideoSourcePageEntries(ComicSource source) async {
  final version = (source.data['pageEntriesVersion'] as num?)?.toInt() ?? 0;
  if (version >= _videoSourcePageEntriesVersion) return;

  addVideoSourcePageEntries(source);

  await appdata.updateSettings(false);
  source.data['pageEntriesVersion'] = _videoSourcePageEntriesVersion;
  await source.saveData();
}
