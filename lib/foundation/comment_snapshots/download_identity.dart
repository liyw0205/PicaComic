import '../../network/custom_download_model.dart';
import '../../network/download_model.dart';
import '../../network/eh_network/eh_download_model.dart';
import '../../network/jm_network/jm_download.dart';
import '../../network/nhentai_network/download.dart';
import '../../network/picacg_network/picacg_download_model.dart';

(String source, String comicId)? downloadedCommentIdentity(
        DownloadedItem item) =>
    switch (item) {
      CustomDownloadedItem() => (item.sourceKey, item.comicId),
      DownloadedComic() => ('picacg', item.comicItem.id),
      DownloadedJmComic() => ('jm', item.comic.id),
      DownloadedGallery() => ('ehentai', item.gallery.link),
      NhentaiDownloadedComic() => (
          'nhentai',
          item.comicID.startsWith('nhentai')
              ? item.comicID.substring('nhentai'.length)
              : item.comicID
        ),
      _ => null,
    };
