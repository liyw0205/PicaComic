part of comic_source;

class ComicSourceParseException implements Exception {
  final String message;

  ComicSourceParseException(this.message);

  @override
  String toString() {
    return message;
  }
}

class ComicSourceParser {
  static const maxSourceBytes = 1024 * 1024;

  /// Normalizes source text before both validation and persistence so reloads
  /// use the same byte budget as the initial parse.
  static String normalizeSource(String js) => js.replaceAll("\r\n", "\n");

  /// Checks the normalized UTF-8 representation used on disk and at runtime.
  static void validateSourceSize(String js) {
    if (utf8.encode(normalizeSource(js)).length > maxSourceBytes) {
      throw ComicSourceParseException("Source file exceeds 1 MiB limit");
    }
  }

  /// comic source key
  String? _key;

  String? _name;

  Future<ComicSource> createAndParse(String js, String fileName,
      {String? expectedKey}) async {
    js = normalizeSource(js);
    validateSourceSize(js);
    if (fileName.isEmpty || fileName.contains(RegExp(r'[/\\]'))) {
      throw ComicSourceParseException('文件名无效');
    }
    if (!fileName.endsWith(".js")) {
      fileName = "$fileName.js";
    }
    var file = File("${App.dataPath}/comic_source/$fileName");
    if (await file.exists()) {
      int i = 0;
      while (await file.exists()) {
        file = File("${App.dataPath}/comic_source/$fileName($i).js");
        i++;
      }
    }
    await writeTextFileAtomically(file, js);
    try {
      return await parse(js, file.path, expectedKey: expectedKey);
    } catch (e) {
      await file.delete();
      rethrow;
    }
  }

  Future<ComicSource> parse(String js, String filePath,
      {String? expectedKey}) async {
    _key = null;
    _name = null;
    js = normalizeSource(js);
    validateSourceSize(js);
    var line1 = js
        .split('\n')
        .firstWhereOrNull((element) => element.removeAllBlank.isNotEmpty);
    if (line1 == null ||
        !line1.startsWith("class ") ||
        !line1.contains("extends ComicSource")) {
      throw ComicSourceParseException("Invalid Content");
    }
    var className = line1.split("class")[1].split("extends ComicSource").first;
    className = className.trim();
    String? installedKey;
    try {
      JsEngine().runCode("""
        (() => {
          $js
          this['temp'] = new $className()
        }).call()
      """);
      _name = JsEngine().runCode("this['temp'].name") ??
          (throw ComicSourceParseException('name is required'));
      var key = JsEngine().runCode("this['temp'].key") ??
          (throw ComicSourceParseException('key is required'));
      var version = JsEngine().runCode("this['temp'].version") ??
          (throw ComicSourceParseException('version is required'));
      var minAppVersion = JsEngine().runCode("this['temp'].minAppVersion");
      var url = JsEngine().runCode("this['temp'].url");
      var matchBriefIdRegex =
          JsEngine().runCode("this['temp'].comic.matchBriefIdRegex");
      if (minAppVersion != null) {
        if (compareSemVer(minAppVersion, appVersion.split('-').first)) {
          throw ComicSourceParseException(
              "minAppVersion $minAppVersion is required");
        }
      }
      if (expectedKey != null && key != expectedKey) {
        throw ComicSourceParseException('来源标识不匹配');
      }
      if (ComicSource.builtIn.any((s) => s.key == key) ||
          (ComicSource._disabled.containsKey(key) &&
              ComicSource._disabled[key]?.filePath != filePath)) {
        throw ComicSourceParseException('该来源已安装');
      }
      for (var source in ComicSource.sources) {
        if (source.key == key) {
          throw ComicSourceParseException("key($key) already exists");
        }
      }
      _key = key;
      _checkKeyValidation();

      JsEngine().runCode("""
        ComicSource.sources.$_key = this['temp'];
        void 0;
      """);
      installedKey = key;

      final account = _loadAccountConfig();
      final explorePageData = _loadExploreData();
      final categoryPageData = _loadCategoryData();
      final categoryComicsData = _loadCategoryComicsData();
      final searchData = _loadSearchData();
      final loadComicFunc = _parseLoadComicFunc();
      final loadComicPagesFunc = _parseLoadComicPagesFunc();
      final getImageLoadingConfigFunc = _parseImageLoadingConfigFunc();
      final getThumbnailLoadingConfigFunc = _parseThumbnailLoadingConfigFunc();
      final favoriteData = _loadFavoriteData();
      final commentsLoader = _parseCommentsLoader();
      final sendCommentFunc = _parseSendCommentFunc();

      late final ComicSource source;
      source = ComicSource(
          _name!,
          key,
          account,
          categoryPageData,
          categoryComicsData,
          favoriteData,
          explorePageData,
          searchData,
          [],
          loadComicFunc,
          loadComicPagesFunc,
          getImageLoadingConfigFunc,
          getThumbnailLoadingConfigFunc,
          matchBriefIdRegex,
          filePath,
          url ?? "",
          version ?? "1.0.0",
          commentsLoader,
          sendCommentFunc,
          chapterCommentsLoader: _parseChapterCommentsLoader(() => source),
          sendChapterCommentFunc: _parseSendChapterCommentFunc(() => source));

      await source.loadData();

      unawaited(Future<void>.delayed(const Duration(milliseconds: 50), () {
        try {
          if (ComicSource.sources
              .any((candidate) => identical(candidate, source))) {
            JsEngine().runCode("ComicSource.sources.$key.init()");
          }
        } catch (e, s) {
          log("Source init failed: ${safeNetworkError(e)}\n$s", "ComicSource",
              LogLevel.warning);
        }
      }));

      return source;
    } catch (_) {
      _removeTemporarySource(installedKey);
      rethrow;
    } finally {
      _clearTemporaryObject();
    }
  }

  void _removeTemporarySource(String? key) {
    if (key == null) return;
    try {
      JsEngine().runCode("delete ComicSource.sources.$key;");
    } catch (e, s) {
      log("Failed to clear temporary source: ${safeNetworkError(e)}\n$s",
          "ComicSource", LogLevel.warning);
    }
  }

  void _clearTemporaryObject() {
    try {
      JsEngine().runCode("delete this['temp'];");
    } catch (e, s) {
      log("Failed to clear parser temporary object: ${safeNetworkError(e)}\n$s",
          "ComicSource", LogLevel.warning);
    }
  }

  _checkKeyValidation() {
    // 仅允许数字和字母以及下划线
    if (!_key!.contains(RegExp(r"^[a-zA-Z0-9_]+$"))) {
      throw ComicSourceParseException("key $_key is invalid");
    }
  }

  bool _checkExists(String index) {
    return JsEngine().runCode("ComicSource.sources.$_key.$index !== null "
        "&& ComicSource.sources.$_key.$index !== undefined");
  }

  dynamic _getValue(String index) {
    return JsEngine().runCode("ComicSource.sources.$_key.$index");
  }

  AccountConfig? _loadAccountConfig() {
    if (!_checkExists("account")) {
      return null;
    }

    Future<Res<bool>> login(account, pwd) async {
      final source = ComicSource.find(_key!);
      if (source == null || source.isBuiltIn) {
        return const Res.error("Comic Source Not Found");
      }
      try {
        await JsEngine().runCode("""
          ComicSource.sources.$_key.account.login(${jsonEncode(account)}, 
          ${jsonEncode(pwd)})
        """);
        if (!identical(ComicSource.find(_key!), source)) {
          return const Res.error("Comic Source Not Found");
        }
        source.data["account"] = <String>[account, pwd];
        await source.saveData();
        return const Res(true);
      } catch (e, s) {
        log("${safeNetworkError(e)}\n$s", "Network", LogLevel.error);
        return Res.error(e.toString());
      }
    }

    void logout() {
      JsEngine().runCode("ComicSource.sources.$_key.account.logout()");
    }

    return AccountConfig(login, _getValue("account.login.website"),
        _getValue("account.registerWebsite"), logout);
  }

  List<ExplorePageData> _loadExploreData() {
    if (!_checkExists("explore")) {
      return const [];
    }
    var length = JsEngine().runCode("ComicSource.sources.$_key.explore.length");
    var pages = <ExplorePageData>[];
    for (int i = 0; i < length; i++) {
      final String title = _getValue("explore[$i].title");
      final String type = _getValue("explore[$i].type");
      Future<Res<List<ExplorePagePart>>> Function()? loadMultiPart;
      Future<Res<List<BaseComic>>> Function(int page)? loadPage;
      if (type == "singlePageWithMultiPart") {
        loadMultiPart = () async {
          try {
            var res = await JsEngine()
                .runCode("ComicSource.sources.$_key.explore[$i].load()");
            return Res(List.from(res.keys
                .map((e) => ExplorePagePart(
                    e,
                    (res[e] as List)
                        .map<CustomComic>((e) => CustomComic.fromJson(e, _key!))
                        .toList(),
                    null))
                .toList()));
          } catch (e, s) {
            log("${safeNetworkError(e)}\n$s", "Data Analysis", LogLevel.error);
            return Res.error(e.toString());
          }
        };
      } else if (type == "multiPageComicList") {
        loadPage = (int page) async {
          try {
            var res = await JsEngine().runCode(
                "ComicSource.sources.$_key.explore[$i].load(${jsonEncode(page)})");
            return Res(
                List.generate(
                    res["comics"].length,
                    (index) =>
                        CustomComic.fromJson(res["comics"][index], _key!)),
                subData: res["maxPage"]);
          } catch (e, s) {
            log("${safeNetworkError(e)}\n$s", "Network", LogLevel.error);
            return Res.error(e.toString());
          }
        };
      }
      pages.add(ExplorePageData(
          title,
          switch (type) {
            "singlePageWithMultiPart" =>
              ExplorePageType.singlePageWithMultiPart,
            "multiPageComicList" => ExplorePageType.multiPageComicList,
            _ =>
              throw ComicSourceParseException("Unknown explore page type $type")
          },
          loadPage,
          loadMultiPart));
    }
    return pages;
  }

  CategoryData? _loadCategoryData() {
    var doc = _getValue("category");

    if (doc?["title"] == null) {
      return null;
    }

    final String title = doc["title"];
    final bool? enableRankingPage = doc["enableRankingPage"];

    var categoryParts = <BaseCategoryPart>[];

    for (var c in doc["parts"]) {
      final String name = c["name"];
      final String type = c["type"];
      final List<String> tags = List.from(c["categories"]);
      final String itemType = c["itemType"];
      final List<String>? categoryParams =
          c["categoryParams"] == null ? null : List.from(c["categoryParams"]);
      if (type == "fixed") {
        categoryParts
            .add(FixedCategoryPart(name, tags, itemType, categoryParams));
      } else if (type == "random") {
        categoryParts.add(
            RandomCategoryPart(name, tags, c["randomNumber"] ?? 1, itemType));
      }
    }

    return CategoryData(
        title: title,
        categories: categoryParts,
        enableRankingPage: enableRankingPage ?? false,
        key: title);
  }

  CategoryComicsData? _loadCategoryComicsData() {
    if (!_checkExists("categoryComics")) return null;
    var options = <CategoryComicsOptions>[];
    for (var element in _getValue("categoryComics.optionList")) {
      LinkedHashMap<String, String> map = LinkedHashMap<String, String>();
      for (var option in element["options"]) {
        if (option.isEmpty || !option.contains("-")) {
          continue;
        }
        var split = option.split("-");
        var key = split.removeAt(0);
        var value = split.join("-");
        map[key] = value;
      }
      options.add(CategoryComicsOptions(
          map,
          List.from(element["notShowWhen"] ?? []),
          element["showWhen"] == null ? null : List.from(element["showWhen"])));
    }
    RankingData? rankingData;
    if (_checkExists("categoryComics.ranking")) {
      var options = <String, String>{};
      for (var option in _getValue("categoryComics.ranking.options")) {
        if (option.isEmpty || !option.contains("-")) {
          continue;
        }
        var split = option.split("-");
        var key = split.removeAt(0);
        var value = split.join("-");
        options[key] = value;
      }
      rankingData = RankingData(options, (option, page) async {
        try {
          var res = await JsEngine().runCode("""
            ComicSource.sources.$_key.categoryComics.ranking.load(
              ${jsonEncode(option)}, ${jsonEncode(page)})
          """);
          return Res(
              List.generate(res["comics"].length,
                  (index) => CustomComic.fromJson(res["comics"][index], _key!)),
              subData: res["maxPage"]);
        } catch (e, s) {
          log("${safeNetworkError(e)}\n$s", "Network", LogLevel.error);
          return Res.error(e.toString());
        }
      });
    }
    return CategoryComicsData(options, (category, param, options, page) async {
      try {
        var res = await JsEngine().runCode("""
          ComicSource.sources.$_key.categoryComics.load(
            ${jsonEncode(category)}, 
            ${jsonEncode(param)}, 
            ${jsonEncode(options)}, 
            ${jsonEncode(page)}
          )
        """);
        return Res(
            List.generate(res["comics"].length,
                (index) => CustomComic.fromJson(res["comics"][index], _key!)),
            subData: res["maxPage"]);
      } catch (e, s) {
        log("${safeNetworkError(e)}\n$s", "Network", LogLevel.error);
        return Res.error(e.toString());
      }
    }, rankingData: rankingData);
  }

  SearchPageData? _loadSearchData() {
    if (!_checkExists("search")) return null;
    var options = <SearchOptions>[];
    for (var element in _getValue("search.optionList") ?? []) {
      LinkedHashMap<String, String> map = LinkedHashMap<String, String>();
      for (var option in element["options"]) {
        if (option.isEmpty || !option.contains("-")) {
          continue;
        }
        var split = option.split("-");
        var key = split.removeAt(0);
        var value = split.join("-");
        map[key] = value;
      }
      options.add(SearchOptions(map, element["label"]));
    }
    return SearchPageData.named(
        searchOptions: options,
        enableLanguageFilter: _getValue("search.enableLanguageFilter") == true,
        enableTagsSuggestions:
            _getValue("search.enableTagsSuggestions") == true,
        loadPage: (keyword, page, searchOption) async {
          try {
            var res = await JsEngine().runCode("""
          ComicSource.sources.$_key.search.load(
            ${jsonEncode(keyword)}, ${jsonEncode(searchOption)}, ${jsonEncode(page)})
        """);
            return Res(
                List.generate(
                    res["comics"].length,
                    (index) =>
                        CustomComic.fromJson(res["comics"][index], _key!)),
                subData: res["maxPage"]);
          } catch (e, s) {
            log("${safeNetworkError(e)}\n$s", "Network", LogLevel.error);
            return Res.error(e.toString());
          }
        });
  }

  LoadComicFunc? _parseLoadComicFunc() {
    return (id) async {
      try {
        var res = await JsEngine().runCode("""
          ComicSource.sources.$_key.comic.loadInfo(${jsonEncode(id)})
        """);
        final returnedIds = [res['comicId'], res['id']];
        if (returnedIds
                .any((value) => value != null && value.toString() != id) ||
            (res['sourceKey'] != null && res['sourceKey'] != _key)) {
          throw const FormatException('Comic detail identity mismatch');
        }
        var tags = <String, List<String>>{};
        (res["tags"] as Map<String, dynamic>?)
            ?.forEach((key, value) => tags[key] = List.from(value ?? const []));
        final rawChapters = res["chapters"] as Map?;
        return Res(ComicInfoData(
          res["title"],
          res["subTitle"],
          res["cover"],
          res["description"],
          tags,
          rawChapters == null || rawChapters.isEmpty
              ? null
              : Map.from(rawChapters),
          ListOrNull.from(res["thumbnails"]),
          // TODO: implement thumbnailLoader
          null,
          res["thumbnailMaxPage"] ?? 1,
          (res["recommend"] as List?)
              ?.map((e) => CustomComic.fromJson(e, _key!))
              .toList(),
          _key!,
          id,
          isFavorite: res["isFavorite"],
          subId: res["subId"],
          pages: ComicInfoData.parsePageCount(res),
          updatedAt: res['updatedAt'] as String?,
          chaptersComplete: (res['chaptersComplete'] as bool?) ?? true,
        ));
      } catch (e, s) {
        log("${safeNetworkError(e)}\n$s", "Network", LogLevel.error);
        return Res.error(e.toString());
      }
    };
  }

  LoadComicPagesFunc? _parseLoadComicPagesFunc() {
    return (id, ep) async {
      try {
        var res = await JsEngine().runCode("""
          ComicSource.sources.$_key.comic.loadEp(${jsonEncode(id)}, ${jsonEncode(ep)})
        """);
        return Res(List.from(res["images"]));
      } catch (e, s) {
        log("${safeNetworkError(e)}\n$s", "Network", LogLevel.error);
        return Res.error(e.toString());
      }
    };
  }

  FavoriteData? _loadFavoriteData() {
    if (!_checkExists("favorites")) return null;

    final bool multiFolder = _getValue("favorites.multiFolder");

    Future<Res<T>> retryZone<T>(Future<Res<T>> Function() func) async {
      final source = ComicSource.find(_key!);
      if (source == null || source.isBuiltIn) {
        return const Res.error("Comic Source Not Found");
      }
      return source.runWithLoginRetry(func);
    }

    Future<Res<bool>> addOrDelFavFunc(comicId, folderId, isAdding) async {
      func() async {
        try {
          await JsEngine().runCode("""
            ComicSource.sources.$_key.favorites.addOrDelFavorite(
              ${jsonEncode(comicId)}, ${jsonEncode(folderId)}, ${jsonEncode(isAdding)})
          """);
          return const Res(true);
        } catch (e, s) {
          log("${safeNetworkError(e)}\n$s", "Network", LogLevel.error);
          return Res<bool>.error(e.toString());
        }
      }

      return retryZone(func);
    }

    Future<Res<List<BaseComic>>> loadComic(int page, [String? folder]) async {
      Future<Res<List<BaseComic>>> func() async {
        try {
          var res = await JsEngine().runCode("""
            ComicSource.sources.$_key.favorites.loadComics(
              ${jsonEncode(page)}, ${jsonEncode(folder)})
          """);
          return Res(
              List.generate(res["comics"].length,
                  (index) => CustomComic.fromJson(res["comics"][index], _key!)),
              subData: res["maxPage"]);
        } catch (e, s) {
          log("${safeNetworkError(e)}\n$s", "Network", LogLevel.error);
          return Res.error(e.toString());
        }
      }

      return retryZone(func);
    }

    Future<Res<Map<String, String>>> Function([String? comicId])? loadFolders;

    Future<Res<bool>> Function(String name)? addFolder;

    Future<Res<bool>> Function(String key)? deleteFolder;

    if (multiFolder) {
      loadFolders = ([String? comicId]) async {
        Future<Res<Map<String, String>>> func() async {
          try {
            var res = await JsEngine().runCode("""
            ComicSource.sources.$_key.favorites.loadFolders(${jsonEncode(comicId)})
          """);
            List<String>? subData;
            if (res["favorited"] != null) {
              subData = List.from(res["favorited"]);
            }
            return Res(Map.from(res["folders"]), subData: subData);
          } catch (e, s) {
            log("${safeNetworkError(e)}\n$s", "Network", LogLevel.error);
            return Res.error(e.toString());
          }
        }

        return retryZone(func);
      };
      addFolder = (name) async {
        try {
          await JsEngine().runCode("""
            ComicSource.sources.$_key.favorites.addFolder(${jsonEncode(name)})
          """);
          return const Res(true);
        } catch (e, s) {
          log("${safeNetworkError(e)}\n$s", "Network", LogLevel.error);
          return Res.error(e.toString());
        }
      };
      deleteFolder = (key) async {
        try {
          await JsEngine().runCode("""
            ComicSource.sources.$_key.favorites.deleteFolder(${jsonEncode(key)})
          """);
          return const Res(true);
        } catch (e, s) {
          log("${safeNetworkError(e)}\n$s", "Network", LogLevel.error);
          return Res.error(e.toString());
        }
      };
    }

    return FavoriteData(
      key: _key!,
      title: _name!,
      multiFolder: multiFolder,
      loadComic: loadComic,
      loadFolders: loadFolders,
      addFolder: addFolder,
      deleteFolder: deleteFolder,
      addOrDelFavorite: addOrDelFavFunc,
    );
  }

  CommentsLoader? _parseCommentsLoader() {
    if (!_checkExists("comic.loadComments")) return null;
    return (id, subId, page, replyTo) async {
      try {
        var res = await JsEngine().runCode("""
          ComicSource.sources.$_key.comic.loadComments(
            ${jsonEncode(id)}, ${jsonEncode(subId)}, ${jsonEncode(page)}, ${jsonEncode(replyTo)})
        """);
        return Res(
            (res["comments"] as List)
                .map((e) => Comment(e["userName"], e["avatar"], e["content"],
                    e["time"], e["replyCount"], e["id"].toString()))
                .toList(),
            subData: res["maxPage"]);
      } catch (e, s) {
        log("${safeNetworkError(e)}\n$s", "Network", LogLevel.error);
        return Res.error(e.toString());
      }
    };
  }

  SendCommentFunc? _parseSendCommentFunc() {
    if (!_checkExists("comic.sendComment")) return null;
    return (id, subId, content, replyTo) async {
      Future<Res<bool>> func() async {
        try {
          await JsEngine().runCode("""
            ComicSource.sources.$_key.comic.sendComment(
              ${jsonEncode(id)}, ${jsonEncode(subId)}, ${jsonEncode(content)}, ${jsonEncode(replyTo)})
          """);
          return const Res(true);
        } catch (e, s) {
          log("${safeNetworkError(e)}\n$s", "Network", LogLevel.error);
          return Res.error(e.toString());
        }
      }

      final source = ComicSource.find(_key!);
      if (source == null || source.isBuiltIn) {
        return const Res.error("Comic Source Not Found");
      }
      return source.runWithLoginRetry(func, requireLogin: false);
    };
  }

  ChapterCommentsLoader? _parseChapterCommentsLoader(
      ComicSource Function() owner) {
    final key = _key!;
    if (JsEngine().runCode(
            'typeof ComicSource.sources.$key.comic.loadChapterComments === "function"') !=
        true) {
      return null;
    }
    return (comicId, chapterId, page, replyTo) async {
      if (comicId.isEmpty || chapterId.isEmpty || page < 1) {
        return const Res.error('Invalid chapter comments request');
      }
      final source = owner();
      return source.runWithLoginRetry(() async {
        try {
          final result = await JsEngine().runCode('''
            ComicSource.sources.$key.comic.loadChapterComments(
              ${jsonEncode(comicId)}, ${jsonEncode(chapterId)},
              ${jsonEncode(page)}, ${jsonEncode(replyTo)})
          ''');
          if (result is! Map || result['comments'] is! List) {
            return const Res.error('Invalid chapter comments response');
          }
          final maxPage = result['maxPage'];
          if (maxPage != null && (maxPage is! int || maxPage < 0)) {
            return const Res.error('Invalid chapter comments pagination');
          }
          final comments = (result['comments'] as List).map((value) {
            if (value is! Map ||
                value['content'] is! String ||
                (value['userName'] != null && value['userName'] is! String) ||
                (value['avatar'] != null && value['avatar'] is! String) ||
                (value['time'] != null && value['time'] is! String) ||
                (value['replyCount'] != null &&
                    (value['replyCount'] is! int || value['replyCount'] < 0)) ||
                (value['id'] != null &&
                    value['id'] is! String &&
                    value['id'] is! int)) {
              throw const FormatException('Invalid chapter comment');
            }
            return Comment(
              value['userName'] ?? '',
              value['avatar'],
              value['content'],
              value['time'],
              value['replyCount'],
              value['id']?.toString(),
            );
          }).toList();
          if (maxPage == 0 && comments.isNotEmpty) {
            return const Res.error('Invalid chapter comments pagination');
          }
          return Res(comments, subData: maxPage);
        } catch (error, stack) {
          log('${safeNetworkError(error)}\n$stack', 'Network', LogLevel.error);
          return Res<List<Comment>>.error(error.toString());
        }
      }, requireLogin: false);
    };
  }

  SendChapterCommentFunc? _parseSendChapterCommentFunc(
      ComicSource Function() owner) {
    final key = _key!;
    if (JsEngine().runCode(
            'typeof ComicSource.sources.$key.comic.sendChapterComment === "function"') !=
        true) {
      return null;
    }
    return (comicId, chapterId, content, replyTo) async {
      if (comicId.isEmpty || chapterId.isEmpty || content.trim().isEmpty) {
        return const Res.error('Invalid chapter comment request');
      }
      final source = owner();
      return source.runWithLoginRetry(() async {
        try {
          final result = await JsEngine().runCode('''
            ComicSource.sources.$key.comic.sendChapterComment(
              ${jsonEncode(comicId)}, ${jsonEncode(chapterId)},
              ${jsonEncode(content)}, ${jsonEncode(replyTo)})
          ''');
          return result == false
              ? const Res<bool>.error('Failed to send chapter comment')
              : const Res(true);
        } catch (error, stack) {
          log('${safeNetworkError(error)}\n$stack', 'Network', LogLevel.error);
          return Res<bool>.error(error.toString());
        }
      }, requireLogin: false);
    };
  }

  GetImageLoadingConfigFunc? _parseImageLoadingConfigFunc() {
    if (!_checkExists("comic.onImageLoad")) {
      return null;
    }
    return (imageKey, comicId, ep) async {
      final result = await JsEngine().runCode("""
          ComicSource.sources.$_key.comic.onImageLoad(
            ${jsonEncode(imageKey)}, ${jsonEncode(comicId)}, ${jsonEncode(ep)})
        """);
      if (result is! Map) {
        throw "function onImageLoad return invalid data";
      }
      return Map<String, dynamic>.from(result);
    };
  }

  GetThumbnailLoadingConfigFunc? _parseThumbnailLoadingConfigFunc() {
    if (!_checkExists("comic.onThumbnailLoad")) {
      return null;
    }
    return (imageKey) {
      var res = JsEngine().runCode("""
          ComicSource.sources.$_key.comic.onThumbnailLoad(${jsonEncode(imageKey)})
        """);
      if (res is! Map) {
        Log.error("Network", "function onThumbnailLoad return invalid data");
        throw "function onThumbnailLoad return invalid data";
      }
      return res as Map<String, dynamic>;
    };
  }
}
