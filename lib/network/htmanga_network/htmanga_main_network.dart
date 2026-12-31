import 'dart:convert';
import 'dart:math';
import 'package:dio/dio.dart';
import 'package:pica_comic/comic_source/built_in/ht_manga.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/network/cache_network.dart';
import 'package:pica_comic/network/cookie_jar.dart';
import 'package:pica_comic/network/htmanga_network/models.dart';
import 'package:pica_comic/network/htmanga_network/account_session.dart';
import 'package:pica_comic/network/app_dio.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/network/network_logging.dart';
import 'package:html/parser.dart';
import 'package:pica_comic/tools/extensions.dart';
import 'package:pica_comic/tools/translations.dart';
import '../../base.dart';

class HtmangaNetwork {
  ///用于获取绅士漫画的网络请求类
  factory HtmangaNetwork() => _cache ?? (_cache = HtmangaNetwork._create());

  static HtmangaNetwork? _cache;

  HtmangaNetwork._create()
      : _cachedNetworkFactory = CachedNetwork.new,
        _dioFactory = _loggedDio;

  HtmangaNetwork.forTesting({
    required Dio Function(BaseOptions?) dioFactory,
    CachedNetwork Function()? cachedNetworkFactory,
  })  : _dioFactory = dioFactory,
        _cachedNetworkFactory = cachedNetworkFactory ?? CachedNetwork.new;

  final Dio Function(BaseOptions?) _dioFactory;
  final CachedNetwork Function() _cachedNetworkFactory;

  static Dio _loggedDio(BaseOptions? options) => logDio(options);

  static String get baseUrl => appdata.settings[31];

  static String? _wwwFallbackUrl(String url, int? statusCode) {
    if (statusCode != 403) return null;
    final uri = Uri.tryParse(url);
    if (uri == null || uri.host.toLowerCase() != 'www.wnacg.com') return null;
    return uri.replace(host: 'wnacg.com').toString();
  }

  /// WNACG has served both the paged and unpaged detail URL forms.
  static List<String> detailUrls(String id, {String? base}) {
    final root = (base ?? baseUrl).replaceFirst(RegExp(r'/$'), '');
    return [
      '$root/photos-index-page-1-aid-$id.html',
      '$root/photos-index-aid-$id.html',
    ];
  }

  /// Resolve image and link attributes from both protocol-relative and
  /// absolute URLs. The site mixes all three forms across its pages.
  static String resolveUrl(String raw, {String? base}) {
    var value = raw.trim();
    if (value.isEmpty) return '';
    // Some markup embeds URLs inside JavaScript string literals, so the value
    // can arrive as `\/\/host\/path`. Left as is, that resolves to
    // `https:////host/path`, which the HTTP client rejects and the cover fails
    // to load. Wrapping quotes are stripped for the same reason.
    if (value.contains(r'\/')) {
      value = value.replaceAll(r'\/', '/');
    }
    while (value.startsWith('"') || value.startsWith("'")) {
      value = value.substring(1);
    }
    while (value.endsWith('"') || value.endsWith("'")) {
      value = value.substring(0, value.length - 1);
    }
    if (value.isEmpty) return '';
    final parsed = Uri.tryParse(value);
    if (parsed?.hasScheme == true) return value;
    if (value.startsWith('//')) return 'https:$value';
    final root = Uri.parse(base ?? baseUrl);
    return root.resolve(value).toString();
  }

  static List<String> _infoParts(String info) => info
      .split(RegExp(r'[,，]'))
      .map((part) => part.replaceAll('\n', '').trim())
      .where((part) => part.isNotEmpty)
      .toList(growable: false);

  static int parsePages(String info) {
    final explicit = RegExp(r'(\d[\d,]*)\s*(?:張圖片|张图片|頁|页|pages?|章|話|话)',
            caseSensitive: false)
        .firstMatch(info);
    final labelled = RegExp(r'(?:頁數|页数|章節|章节|圖片數|图片数)\s*[：:]\s*(\d[\d,]*)',
            caseSensitive: false)
        .firstMatch(info);
    final parts = _infoParts(info);
    final fallback = parts
        .where((part) => !RegExp(r'\d{4}[-/.]\d').hasMatch(part))
        .map((part) => RegExp(r'^\d[\d,]*$').firstMatch(part)?.group(0))
        .whereType<String>()
        .firstOrNull;
    final value = labelled?.group(1) ?? explicit?.group(1) ?? fallback;
    return int.tryParse(value?.replaceAll(',', '') ?? '') ?? 0;
  }

  static String parseTime(String info) {
    final parts = _infoParts(info);
    for (final part in parts) {
      if (!RegExp(r'\d[\d,]*\s*(?:張圖片|张图片|頁|页|pages?|章|話|话)',
              caseSensitive: false)
          .hasMatch(part)) {
        return part;
      }
    }
    return parts.firstOrNull ?? '';
  }

  /// Reads page count and date from either desktop or mobile card info text.
  ///
  /// Desktop: `2026-12-31, 12頁`; mobile: `16張圖片， 創建於2026-12-31`.
  static ({int pages, String time}) parseCardInfo(String info) {
    final pages = parsePages(info);
    final date = RegExp(r'(20\d{2}[-/.]\d{1,2}[-/.]\d{1,2})').firstMatch(info);
    return (pages: pages, time: date?.group(1) ?? parseTime(info));
  }

  static HtComicBrief? _mobileCard(dynamic item) {
    final linkEl = item.querySelector('a.ImgA') ?? item.querySelector('a');
    final href = linkEl?.attributes['href'] ?? '';
    final idMatch = RegExp(r'(?<=-aid-)(\d+)').firstMatch(href);
    if (idMatch == null) return null;
    final img = item.querySelector('img');
    final nameEl = item.querySelector('a.txtA') ??
        item.querySelector('a[title]') ??
        linkEl;
    final info = item.querySelector('span.info')?.text ?? '';
    final parsed = parseCardInfo(info);
    return HtComicBrief(
      (nameEl?.text ?? nameEl?.attributes['title'] ?? '').trim(),
      parsed.time,
      resolveUrl(img?.attributes['src'] ?? ''),
      idMatch.group(1)!,
      parsed.pages,
    );
  }

  static String firstNonEmptyText(Iterable<String> values) => values
      .map((value) => value.trim())
      .firstWhere((value) => value.isNotEmpty, orElse: () => '');

  static bool isDetailPage(String html) =>
      parse(html).querySelector('div.userwrap > h2') != null;

  /// Reads the chapter links used by the current WNACG series detail page.
  ///
  /// Older single-gallery pages do not contain any of these nodes and return
  /// null, which keeps their existing one-episode behaviour intact.
  static Map<String, String>? parseChapterLinks(String html) {
    final document = parse(html);
    final chapters = <String, String>{};
    final nodes = document.querySelectorAll(
      '[data-chid], .sr_compact a[href], '
      'a[href*="photos-slide-aid-"], a[href*="photos-list-aid-"]',
    );
    for (final node in nodes) {
      final id = firstNonEmptyText([
        node.attributes['data-chid'] ?? '',
        ...RegExp(r'photos-(?:slide|list)-aid-(\d+)')
            .allMatches(node.attributes['href'] ?? '')
            .map((match) => match.group(1) ?? ''),
      ]);
      if (id.isEmpty) continue;
      final title = firstNonEmptyText([
        node.text,
        node.attributes['title'] ?? '',
      ]);
      if (title.isNotEmpty) chapters[id] = title;
    }
    return chapters.isEmpty ? null : chapters;
  }

  static List<String> parseImageList(String script) {
    final normalized = script.replaceAll(r'\/', '/');
    final imageUrls = RegExp(
      r'''url\s*:[^"']*\\?["']((?:https?:)?//[^"'\s\\]+)''',
    )
        .allMatches(normalized)
        .map((match) => resolveUrl(match[1]!))
        .where((url) => url.isNotEmpty)
        .toSet();
    if (imageUrls.isNotEmpty) return imageUrls.toList(growable: false);

    return RegExp(r'''(?:(?:https?:)?//)[^"'\s<>]+''')
        .allMatches(normalized)
        .map((match) => resolveUrl(match[0]!))
        .where((url) => url.isNotEmpty)
        .toSet()
        .toList(growable: false);
  }

  void logout() {
    SingleInstanceCookieJar.instance?.deleteUri(Uri.parse(baseUrl));
  }

  ///基本的Get请求
  Future<Res<String>> get(String url,
      {bool cache = true, Map<String, String>? headers}) async {
    final dio = _cachedNetworkFactory();
    final cookieGuard = HtAccountSession.cookieResponseGuard();
    Future<CachedNetworkRes<String>> request(String requestUrl) => dio.get(
          requestUrl,
          BaseOptions(
            headers: {"User-Agent": webUA, if (headers != null) ...headers},
            extra: {CookieManagerSql.responseGuardKey: cookieGuard},
          ),
          cookieJar: SingleInstanceCookieJar.instance,
          expiredTime: cache ? CacheExpiredTime.short : CacheExpiredTime.no,
        );

    try {
      final res = await request(url);
      if (res.url.contains("users-login")) {
        return Res(null, errorMessage: "未登录或登录到期".tl);
      }
      return Res(res.data);
    } on DioException catch (e) {
      if (e.type == DioExceptionType.connectionTimeout ||
          e.type == DioExceptionType.sendTimeout ||
          e.type == DioExceptionType.receiveTimeout) {
        return const Res(null, errorMessage: "连接超时");
      }
      final retryUrl = _wwwFallbackUrl(url, e.response?.statusCode);
      if (retryUrl == null) return Res(null, errorMessage: e.toString());
      try {
        final res = await request(retryUrl);
        if (res.url.contains("users-login")) {
          return Res(null, errorMessage: "未登录或登录到期".tl);
        }
        return Res(res.data);
      } catch (retryError) {
        return Res(null, errorMessage: retryError.toString());
      }
    } catch (e) {
      return Res(null, errorMessage: e.toString());
    }
  }

  ///基本的Post请求
  Future<Res<String>> post(String url, String data,
      {CookieJarSql? cookieJar,
      CancelToken? cancelToken,
      bool Function()? isCurrent}) async {
    final dio = _dioFactory(BaseOptions(
      headers: {
        "User-Agent": webUA,
        "Content-Type": "application/x-www-form-urlencoded; charset=UTF-8",
      },
      extra: {
        CookieManagerSql.responseGuardKey:
            isCurrent ?? HtAccountSession.cookieResponseGuard(),
      },
    ));
    dio.interceptors
        .add(CookieManagerSql(cookieJar ?? SingleInstanceCookieJar.instance!));
    try {
      var res = await dio.post(url, data: data, cancelToken: cancelToken);
      return Res(res.data);
    } on DioException catch (e) {
      if (e.type == DioExceptionType.connectionTimeout ||
          e.type == DioExceptionType.sendTimeout ||
          e.type == DioExceptionType.receiveTimeout) {
        return const Res(null, errorMessage: "连接超时");
      }
      final uri = Uri.tryParse(url);
      final retryUrl = uri?.path == '/users-check_login.html'
          ? _wwwFallbackUrl(url, e.response?.statusCode)
          : null;
      if (retryUrl == null) return Res(null, errorMessage: e.toString());
      try {
        final res =
            await dio.post(retryUrl, data: data, cancelToken: cancelToken);
        return Res(res.data);
      } catch (retryError) {
        return Res(null, errorMessage: retryError.toString());
      }
    } catch (e) {
      return Res(null, errorMessage: e.toString());
    } finally {
      dio.close(force: true);
    }
  }

  ///登录
  Future<Res<bool>> login(String account, String pwd, [bool saveData = true]) =>
      loginWithCookies(account, pwd,
          cookieJar: SingleInstanceCookieJar.instance!,
          site: Uri.parse(baseUrl));

  Future<Res<bool>> loginWithCookies(String account, String pwd,
      {required CookieJarSql cookieJar,
      required Uri site,
      CancelToken? cancelToken,
      bool Function()? isCurrent}) async {
    var res = await post(
      site.resolve('/users-check_login.html').toString(),
      "login_name=${Uri.encodeComponent(account)}&login_pass=${Uri.encodeComponent(pwd)}",
      cookieJar: cookieJar,
      cancelToken: cancelToken,
      isCurrent: isCurrent,
    );
    if (res.error) {
      return Res(null, errorMessage: res.errorMessage);
    }
    try {
      var json = const JsonDecoder().convert(res.data);
      if (json["html"].contains("登錄成功")) {
        return const Res(true);
      }
      return Res(null, errorMessage: json["html"]);
    } catch (e) {
      return Res(null, errorMessage: e.toString());
    }
  }

  static bool isWebAccountPage(String html) {
    final document = parse(html);
    final text = document.body?.text ?? '';
    if (text.contains('需要登錄') ||
        text.contains('需要登录') ||
        document.querySelector(
                'input[name="login_name"], input[name="login_pass"]') !=
            null) {
      return false;
    }
    // The existing account-only favorites endpoint serves this selector.
    return document
        .querySelectorAll('select[name="favc_id"], select#favc_id')
        .any((select) => select.querySelector('option') != null);
  }

  Future<Res<bool>> verifyWebSession(
      {required Uri site,
      required CookieJarSql cookieJar,
      required CancelToken cancelToken,
      required bool Function() isCurrent}) async {
    final dio = _dioFactory(BaseOptions(
      headers: {'User-Agent': webUA},
      responseType: ResponseType.plain,
      followRedirects: false,
      connectTimeout: const Duration(seconds: 15),
      receiveTimeout: const Duration(seconds: 15),
      sendTimeout: const Duration(seconds: 15),
      validateStatus: (status) =>
          status != null && status >= 200 && status < 400,
      extra: {CookieManagerSql.responseGuardKey: isCurrent},
    ));
    dio.interceptors.add(CookieManagerSql(cookieJar));
    final url = site.resolve('/users-addfav-id-210814.html').toString();
    Future<Res<bool>> request(String target) async {
      final response = await dio.get<String>(target, cancelToken: cancelToken);
      return Res(response.statusCode == 200 &&
          isCurrent() &&
          isWebAccountPage(response.data ?? ''));
    }

    try {
      try {
        return await request(url);
      } on DioException catch (error) {
        final fallback = _wwwFallbackUrl(url, error.response?.statusCode);
        if (fallback == null) rethrow;
        return await request(fallback);
      }
    } on DioException catch (error) {
      if (CancelToken.isCancel(error) || !isCurrent()) return const Res(false);
      LogManager.addLog(LogLevel.warning, 'HT login',
          'Verification failed: ${error.type.name}, status: ${error.response?.statusCode}');
      return const Res.error('登录验证失败');
    } finally {
      dio.close(force: true);
    }
  }

  Future<Res<bool>> loginFromAppdata() async {
    var res = await htManga.reLogin();
    return res ? const Res(true) : const Res.error("error");
  }

  Future<Res<HtHomePageData>> getHomePage() async {
    var res = await get(baseUrl, cache: false);
    if (res.error) {
      return Res(null, errorMessage: res.errorMessage);
    }
    try {
      var document = parse(res.data);
      var titles = document.querySelectorAll("div.title_sort");
      var comicBlocks = document.querySelectorAll("div.bodywrap");
      Map<String, String> titleRes = {};
      for (var title in titles) {
        final titleNode = title.querySelector("div.title_h2");
        final linkNode = title.querySelector("div.r > a");
        if (titleNode == null || linkNode == null) continue;
        var text = titleNode.text;
        text = text.replaceAll("\n", "").removeAllBlank;
        var link = linkNode.attributes["href"] ?? '';
        link = resolveUrl(link);
        titleRes[text] = link;
      }
      var comicsRes = <List<HtComicBrief>>[];
      for (var block in comicBlocks) {
        var cs = block.querySelectorAll("div.gallary_wrap > ul.cc > li");
        var comics = <HtComicBrief>[];
        for (var c in cs) {
          try {
            var link = c.querySelector("div.pic_box > a")!.attributes["href"]!;
            var id = RegExp(r"(?<=-aid-)[0-9]+").firstMatch(link)![0]!;
            var image =
                c.querySelector("div.pic_box > a > img")!.attributes["src"]!;
            image = resolveUrl(image);
            var name = c.querySelector("div.info > div.title > a")!.text;
            var infoCol = c.querySelector("div.info > div.info_col")!.text;
            final parsed = parseCardInfo(infoCol);
            comics
                .add(HtComicBrief(name, parsed.time, image, id, parsed.pages));
          } catch (_) {
            continue;
          }
        }
        comicsRes.add(comics);
      }
      // Mobile homepage: each section is div.imgBox containing a Sub_H2
      // heading (span.Title + optional link) followed by ul.col_3_2 > li cards.
      if (comicsRes.isEmpty) {
        for (final block in document.querySelectorAll("div.imgBox")) {
          final titleNode = block.querySelector("div.Sub_H2 span.Title");
          if (titleNode == null) continue;
          final linkNode = block.querySelector("div.Sub_H2 a");
          var text = titleNode.text.replaceAll("\n", "").removeAllBlank;
          if (text.isEmpty) continue;
          final href = linkNode?.attributes["href"] ?? '';
          titleRes[text] =
              href.isEmpty ? resolveUrl('/albums.html') : resolveUrl(href);
          final comics = <HtComicBrief>[];
          for (final item in block.querySelectorAll("ul.col_3_2 > li")) {
            final parsed = _mobileCard(item);
            if (parsed != null) comics.add(parsed);
          }
          comicsRes.add(comics);
        }
      }
      if (comicsRes.length != titleRes.length) {
        throw Exception("漫画块数量和标题数量不相等");
      }
      if (comicsRes.isEmpty) {
        throw Exception("未找到漫画列表");
      }
      return Res(HtHomePageData(comicsRes, titleRes));
    } catch (e, s) {
      LogManager.addLog(
          LogLevel.error, "Data Analyze", "${safeNetworkError(e)}\n$s");
      return Res(null, errorMessage: "解析失败: $e");
    }
  }

  /// 获取给定漫画列表页面的漫画
  Future<Res<List<HtComicBrief>>> getComicList(String url, int page,
      {bool searchPage = false}) async {
    if (page != 1) {
      if (url.contains("search")) {
        url = "$url&p=$page";
      } else if (url.contains("ranking")) {
        url = url.replaceAll("ranking", "ranking-page-$page");
      } else {
        if (!url.contains("-")) {
          url = url.replaceAll(".html", "-.html");
        }
        url = url.replaceAll("index", "");
        var lr = url.split("albums-");
        lr[1] = "index-page-$page${lr[1]}";
        url = "${lr[0]}albums-${lr[1]}";
      }
    }
    var res = await get(url, cache: false);
    if (res.error) {
      return Res(null, errorMessage: res.errorMessage);
    }
    try {
      var document = parse(res.data);
      var comics = <HtComicBrief>[];
      var seen = <String>{};
      for (var comic in document
          .querySelectorAll("div.grid div.gallary_wrap > ul.cc > li")) {
        try {
          var link =
              comic.querySelector("div.pic_box > a")!.attributes["href"]!;
          var id = RegExp(r"(?<=-aid-)[0-9]+").firstMatch(link)![0]!;
          if (!seen.add(id)) continue;
          var image =
              comic.querySelector("div.pic_box > a > img")!.attributes["src"]!;
          image = resolveUrl(image);
          var name = comic
              .querySelector("div.info > div.title > a")!
              .attributes["title"]
              ?.replaceAll("<em>", "")
              .replaceAll("</em>", "");
          name = name ??
              comic
                  .querySelector("div.info > div.title > a")!
                  .text
                  .replaceAll("<em>", "")
                  .replaceAll("</em>", "");
          var infoCol = comic.querySelector("div.info > div.info_col")!.text;
          final parsed = parseCardInfo(infoCol);
          comics.add(HtComicBrief(name, parsed.time, image, id, parsed.pages));
        } catch (e) {
          continue;
        }
      }
      // The site's mobile markup (ul.col_2 / #classify_container lists).
      for (final item in [
        ...document.querySelectorAll("ul.col_2 > li"),
        ...document.querySelectorAll("#classify_container > li"),
      ]) {
        final parsed = _mobileCard(item);
        if (parsed == null || !seen.add(parsed.id)) continue;
        comics.add(parsed);
      }
      int pages;
      try {
        if (searchPage) {
          var result =
              int.parse(document.querySelectorAll("p.result > b")[0].text.nums);
          var comicsOnePage = document
              .querySelectorAll("div.grid div.gallary_wrap > ul.cc > li")
              .length;
          pages = result ~/ comicsOnePage + 1;
        } else {
          var pagesLink = document.querySelectorAll("div.f_left.paginator > a");
          pages = int.parse(pagesLink.last.text);
        }
      } catch (e) {
        try {
          pages = favoriteFolderPages(res.data, page);
        } catch (_) {
          pages = 1;
        }
      }
      if (comics.isEmpty &&
          document.querySelectorAll("ul.col_2 > li").isNotEmpty) {
        pages = favoriteFolderPages(res.data, page);
      }
      return Res(comics, subData: pages);
    } catch (e, s) {
      LogManager.addLog(
          LogLevel.error, "Data Analyse", "${safeNetworkError(e)}\n$s");
      return Res(null, errorMessage: e.toString());
    }
  }

  Future<Res<List<HtComicBrief>>> search(String keyword, int page) async {
    return getComicList(
        "$baseUrl/search/?q=${Uri.encodeComponent(keyword)}&f=_all&s=create_time_DESC&syn=yes",
        page,
        searchPage: true);
  }

  /// 获取漫画详情, subData为第一页的缩略图
  Future<Res<HtComicInfo>> getComicInfo(String id) async {
    Res<String>? res;
    String? lastError;
    for (final url in detailUrls(id)) {
      final candidate = await get(url, cache: false);
      if (!candidate.error) {
        if (!isDetailPage(candidate.data)) {
          lastError = 'WNACG detail page marker not found';
          continue;
        }
        res = candidate;
        break;
      }
      lastError = candidate.errorMessage;
    }
    if (res == null) {
      return Res(null, errorMessage: lastError);
    }
    try {
      var document = parse(res.data);
      var name = document.querySelector("div.userwrap > h2")!.text;
      var coverPath = document
          .querySelector(
              "div.userwrap > div.asTB > div.asTBcell.uwthumb > img")!
          .attributes["src"]!;
      coverPath = resolveUrl(coverPath);
      var labels = document.querySelectorAll("div.asTBcell.uwconn > label");
      final categoryLabel = labels.firstWhere(
        (label) => label.text.contains(RegExp(r'分類|分类')),
        orElse: () => labels.first,
      );
      final category = categoryLabel.text.contains('：')
          ? categoryLabel.text.split('：').sublist(1).join('：').trim()
          : categoryLabel.text.trim();
      final chapters = parseChapterLinks(res.data);
      final countLabel = labels.firstWhere(
        (label) => label.text
            .contains(RegExp(r'頁|页|章|話|话|pages?', caseSensitive: false)),
        orElse: () => labels.length > 1 ? labels[1] : categoryLabel,
      );
      final countText = countLabel.text.split('：').last;
      final pages = chapters?.length ?? parsePages(countText);
      var tagsDom = document.querySelectorAll("a.tagshow");
      var tags = <String, String>{};
      for (var tag in tagsDom) {
        var link = resolveUrl(tag.attributes["href"] ?? '');
        tags[tag.text] = link;
      }
      var description = firstNonEmptyText(document
          .querySelectorAll("div.asTBcell.uwconn > p")
          .map((paragraph) => paragraph.text));
      var uploader =
          document.querySelector("div.asTBcell.uwuinfo > a > p")!.text;
      var avatar = document
          .querySelector("div.asTBcell.uwuinfo > a > img")!
          .attributes["src"]!;
      avatar = resolveUrl(avatar);
      var uploadNum = int.parse(
          document.querySelector("div.asTBcell.uwuinfo > p > font")!.text);
      var photosDom = document.querySelectorAll("div.pic_box.tb > a > img");
      var photos = List<String>.generate(photosDom.length,
          (index) => resolveUrl(photosDom[index].attributes["src"] ?? ''));
      return Res(HtComicInfo(id, coverPath, name, category, pages, tags,
          description, uploader, avatar, uploadNum, photos,
          chapters: chapters));
    } catch (e, s) {
      LogManager.addLog(
          LogLevel.error, "Data Analyse", "${safeNetworkError(e)}\n$s");
      return Res(null, errorMessage: e.toString());
    }
  }

  Future<Res<List<String>>> getThumbnails(String id, int page) async {
    final root = baseUrl.replaceFirst(RegExp(r'/$'), '');
    var res = await get("$root/photos-index-page-$page-aid-$id.html");
    if (page == 1 && (res.error || !isDetailPage(res.data))) {
      final fallback = await get("$root/photos-index-aid-$id.html");
      if (fallback.error) {
        return Res(null, errorMessage: fallback.errorMessage);
      }
      res = fallback;
    }
    if (res.error) {
      return Res(null, errorMessage: res.errorMessage);
    }
    try {
      var document = parse(res.data);
      var photosDom = document.querySelectorAll("div.pic_box.tb > a > img");
      var photos = List<String>.generate(photosDom.length,
          (index) => resolveUrl(photosDom[index].attributes["src"] ?? ''));
      return Res(photos);
    } catch (e, s) {
      LogManager.addLog(
          LogLevel.error, "Data Analyse", "${safeNetworkError(e)}\n$s");
      return Res(null, errorMessage: e.toString());
    }
  }

  Future<Res<List<String>>> getImages(String id) async {
    final root = baseUrl.replaceFirst(RegExp(r'/$'), '');
    var res = await get("$root/photos-gallery-aid-$id.html");
    if (res.error) {
      return Res(null, errorMessage: res.errorMessage);
    }
    try {
      final images = parseImageList(res.data);
      if (images.isEmpty) {
        return const Res.error("图片列表为空");
      }
      return Res(images);
    } catch (e, s) {
      LogManager.addLog(
          LogLevel.error, "Data Analyse", "${safeNetworkError(e)}\n$s");
      return Res(null, errorMessage: e.toString());
    }
  }

  /// 获取收藏夹
  ///
  /// 返回Map, 值为收藏夹名，键为ID
  /// Parses the favorites category selector.
  ///
  /// The site used to render plain `<option value="id">name</option>` items;
  /// its current modal uses a custom dropdown of
  /// `<div class="af-cs-item" data-val="id">name</div>`. Both forms are read so
  /// older mirrors and cached pages keep working.
  static Map<String, String> parseFavoriteFolders(String html) {
    var document = parse(html);
    var data = <String, String>{};
    for (var option in document.querySelectorAll("option")) {
      final id = option.attributes["value"]?.trim() ?? '';
      if (id.isEmpty) continue;
      final name = option.text.trim();
      if (name.isNotEmpty) data[id] = name;
    }
    for (var item in document.querySelectorAll(".af-cs-item")) {
      final id = item.attributes["data-val"]?.trim() ?? '';
      if (id.isEmpty) continue;
      final name = item.text.trim();
      if (name.isNotEmpty) data[id] = name;
    }
    return data;
  }

  Future<Res<Map<String, String>>> getFolders() async {
    var res = await get("$baseUrl/users-addfav-id-210814.html", cache: false);
    if (res.error) {
      return Res(null, errorMessage: res.errorMessage);
    }
    try {
      return Res(parseFavoriteFolders(res.data));
    } catch (e, s) {
      LogManager.addLog(
          LogLevel.error, "Data Analyse", "${safeNetworkError(e)}\n$s");
      return Res(null, errorMessage: e.toString());
    }
  }

  Future<bool> createFolder(String name) async => !(await post(
          "$baseUrl/users-favc_save-id.html",
          "favc_name=${Uri.encodeComponent(name)}"))
      .error;

  Future<bool> deleteFolder(String id) async => !(await get(
          "$baseUrl/users-favclass_del-id-$id.html"
          "?ajax=true&_t=${Random.secure().nextDouble()}",
          cache: false))
      .error;

  Future<Res<bool>> addFavorite(String comicId, String folderId) async {
    var res = await post(
        "$baseUrl/users-save_fav-id-$comicId.html", "favc_id=$folderId");
    if (res.error) {
      return Res(null, errorMessage: res.errorMessage);
    }
    return const Res(true);
  }

  Future<Res<bool>> delFavorite(String favoriteId) async {
    var res = await get(
      "$baseUrl/users-fav_del-id-$favoriteId.html?"
      "ajax=true&_t=${Random.secure().nextDouble()}",
      cache: false,
    );
    if (res.error) {
      return Res(null, errorMessage: res.errorMessage);
    }
    return const Res(true);
  }

  static String? _favoriteIdOf(dynamic element) {
    final onclick = (element.attributes["onclick"] ?? '').toString();
    final href = (element.attributes["href"] ?? '').toString();
    final match = RegExp(r'del-id-(\d+)').firstMatch('$onclick $href');
    return match?.group(1);
  }

  static final _comicIdPattern = RegExp(r'(?<=-aid-)(\d+)');
  static final _comicLinkPattern =
      RegExp(r'photos-index(?:-page-\d+)?-aid-\d+');

  /// First link inside [scope] that points at a gallery detail page.
  static dynamic _favoriteComicLink(dynamic scope) {
    for (final link in scope.querySelectorAll('a[href]')) {
      final href = link.attributes['href'] ?? '';
      if (_comicLinkPattern.hasMatch(href)) return link;
    }
    return null;
  }

  /// Finds the card element around [link] without relying on site class names.
  ///
  /// Walks up while the ancestor still holds a single comic id, stopping at a
  /// container that already covers other comics (or the document itself).
  static dynamic _favoriteCardFor(dynamic link) {
    dynamic card;
    dynamic node = link;
    while (node.parent != null) {
      final parent = node.parent;
      final tag = parent.localName?.toString().toLowerCase();
      if (tag == 'body' || tag == 'html') break;
      final ids = <String>{};
      for (final other in parent.querySelectorAll('a[href]')) {
        final match =
            _comicIdPattern.firstMatch(other.attributes['href'] ?? '');
        if (match != null) ids.add(match.group(1)!);
      }
      if (ids.length > 1) break;
      card = parent;
      node = parent;
    }
    return card;
  }

  /// Generic, markup-agnostic favorites fallback.
  ///
  /// The desktop UA response uses card classes that have changed across site
  /// revisions; anchoring on the gallery link (`photos-index...-aid-N`) keeps
  /// parsing working regardless of the surrounding wrapper.
  static List<HtComicBrief> _parseFavoriteCardsByLink(
      dynamic document, Set<String> seen) {
    final comics = <HtComicBrief>[];
    final confirmed = <HtComicBrief>[];
    final used = <String>{};
    // A favorites page normally exposes a per-item remove action. When such
    // markers exist, only cards carrying one are favorites; recommendations
    // and sidebar links elsewhere on the page are ignored.
    var pageHasFavoriteMarkers = false;
    for (final node in document.querySelectorAll('[onclick], a[href]')) {
      if (_favoriteIdOf(node) != null) {
        pageHasFavoriteMarkers = true;
        break;
      }
    }
    for (final anchor in document.querySelectorAll('a[href]')) {
      final href = anchor.attributes['href'] ?? '';
      if (!_comicLinkPattern.hasMatch(href)) continue;
      final idMatch = _comicIdPattern.firstMatch(href);
      if (idMatch == null || !used.add(idMatch.group(1)!)) continue;
      final card = _favoriteCardFor(anchor) ?? anchor.parent ?? anchor;
      String name = anchor.text.trim();
      if (name.isEmpty) {
        for (final other in card.querySelectorAll('a[href]')) {
          if ((other.attributes['href'] ?? '') != href) continue;
          final title = other.attributes['title']?.trim() ?? '';
          if (title.isNotEmpty) {
            name = title;
            break;
          }
          if (other.text.trim().isNotEmpty) {
            name = other.text.trim();
            break;
          }
        }
      }
      String cover = '';
      for (final img in card.querySelectorAll('img')) {
        for (final attr in const [
          'data-original',
          'data-src',
          'data-lazy-src',
          'src'
        ]) {
          final raw = img.attributes[attr]?.trim() ?? '';
          if (raw.isEmpty || raw.startsWith('data:')) continue;
          if (RegExp(r'(avatar|logo|icon|qrcode)', caseSensitive: false)
              .hasMatch(raw)) {
            continue;
          }
          cover = resolveUrl(raw);
          break;
        }
        if (cover.isNotEmpty) break;
      }
      final text = card.text;
      final dateTime = RegExp(
              r'20\d{2}[-/.]\d{1,2}[-/.]\d{1,2}(?:\s+\d{1,2}:\d{2}(?::\d{2})?)?')
          .firstMatch(text);
      final info = parseCardInfo(text);
      String? favoriteId;
      for (final node in card.querySelectorAll('[onclick], a[href]')) {
        final candidate = _favoriteIdOf(node);
        if (candidate != null) {
          favoriteId = candidate;
          break;
        }
      }
      // A favorite card carries a delete marker, cover, and a timestamp. Card
      // wrappers that only look like a list (recommendations, navigation) are
      // kept out unless the strict pass found nothing at all.
      final strict = favoriteId != null &&
          cover.isNotEmpty &&
          (dateTime != null || info.pages > 0);
      final parsed = HtComicBrief(
        name,
        dateTime?.group(0) ?? info.time,
        cover,
        idMatch.group(1)!,
        info.pages,
        favoriteId: favoriteId,
      );
      if (strict) {
        confirmed.add(parsed);
      } else if (!pageHasFavoriteMarkers &&
          cover.isNotEmpty &&
          (dateTime != null || info.pages > 0)) {
        comics.add(parsed);
      }
    }
    if (confirmed.isNotEmpty) {
      seen.addAll(confirmed.map((comic) => comic.id));
      return confirmed;
    }
    seen.addAll(comics.map((comic) => comic.id));
    return comics;
  }

  /// Parses a favorites-folder page.
  ///
  /// The site switched from desktop `div.asTB` cards to mobile `div.itemBox`
  /// cards on the `users-users_fav` server-rendered pages; both shapes are
  /// accepted so old markup and cached pages still parse.
  static List<HtComicBrief> parseFavoriteFolderComics(String html) {
    final document = parse(html);
    final comics = <HtComicBrief>[];
    final seen = <String>{};
    for (final comic in document.querySelectorAll('div.asTB')) {
      final coverEl = comic.querySelector('div.asTBcell.thumb > div > img') ??
          comic.querySelector('img');
      final linkEl =
          comic.querySelector('div.box_cel.u_listcon > p.l_title > a') ??
              _favoriteComicLink(comic);
      final link = linkEl?.attributes['href'] ?? '';
      final idMatch = RegExp(r'(?<=-aid-)(\d+)').firstMatch(link);
      if (idMatch == null || !seen.add(idMatch.group(1)!)) continue;
      final timeText = (comic
                  .querySelector('div.box_cel.u_listcon > p.l_catg > span')
                  ?.text ??
              '')
          .replaceAll('創建時間：', '')
          .trim();
      final info =
          comic.querySelector('div.box_cel.u_listcon > p.l_detla')?.text ?? '';
      final pages = int.tryParse(
              RegExp(r'(?<=頁數：)(\d+)').firstMatch(info)?.group(1) ?? '') ??
          0;
      final delEl = comic.querySelector('div.box_cel.u_listcon > p.alopt > a');
      comics.add(HtComicBrief(
        (linkEl?.text ?? '').trim(),
        timeText,
        resolveUrl(coverEl?.attributes['src'] ?? ''),
        idMatch.group(1)!,
        pages,
        favoriteId: delEl == null ? null : _favoriteIdOf(delEl),
      ));
    }
    for (final item in document.querySelectorAll('div.itemBox')) {
      final linkEl = item.querySelector('div.itemTxt .title p.subname a') ??
          item.querySelector('div.itemTxt .title a') ??
          _favoriteComicLink(item);
      final href = linkEl?.attributes['href'] ?? '';
      final idMatch = RegExp(r'(?<=-aid-)(\d+)').firstMatch(href);
      if (idMatch == null || !seen.add(idMatch.group(1)!)) continue;
      final coverEl = item.querySelector('div.itemImg img');
      final timeText =
          (item.querySelector('div.itemTxt p.To_p span.fred')?.text ?? '')
              .replaceAll('創建時間：', '')
              .trim();
      final delEl = item.querySelector('a.can');
      final name = (linkEl?.text ?? linkEl?.attributes['title'] ?? '').trim();
      comics.add(HtComicBrief(
        name,
        timeText,
        resolveUrl(coverEl?.attributes['src'] ?? ''),
        idMatch.group(1)!,
        0,
        favoriteId: delEl == null ? null : _favoriteIdOf(delEl),
      ));
    }
    if (comics.isNotEmpty) return comics;
    final fallback = _parseFavoriteCardsByLink(document, seen);
    if (fallback.isNotEmpty) return fallback;
    return comics;
  }

  /// Highest page number shown in either the legacy or mobile paginator.
  static int favoriteFolderPages(String html, int fallbackPage) {
    final document = parse(html);
    var highest = 0;
    for (final node in [
      ...document.querySelectorAll('div.f_left.paginator > a'),
      ...document.querySelectorAll('div.block-pagination .page a'),
      ...document.querySelectorAll('div.block-pagination .page span'),
      ...document.querySelectorAll('a[href*="users_fav-page-"]'),
    ]) {
      final value = int.tryParse(node.text.trim());
      if (value != null && value > highest) highest = value;
      final href = (node.attributes['href'] ?? '').toString();
      final fromHref = int.tryParse(
          RegExp(r'users_fav-page[-_](\d+)').firstMatch(href)?.group(1) ?? '');
      if (fromHref != null && fromHref > highest) highest = fromHref;
    }
    return highest >= fallbackPage ? highest : fallbackPage;
  }

  ///获取收藏夹中的漫画
  Future<Res<List<HtComicBrief>>> getFavoriteFolderComics(
      String folderId, int page) async {
    final url = "$baseUrl/users-users_fav-page-$page-c-$folderId.html";
    Future<Res<String>> fetch({String? userAgent}) => get(
          url,
          cache: false,
          headers: userAgent == null ? null : {'User-Agent': userAgent},
        );

    // The site serves a mobile card layout to phone UAs and a legacy desktop
    // layout to web UAs. Request the mobile layout first (it is the shape the
    // site currently renders and parses reliably), then fall back to the
    // default UA if the response has no cards at all.
    var res = await fetch(userAgent: mobileUserAgent);
    var html = res.error ? null : res.data;
    var comics =
        html == null ? <HtComicBrief>[] : parseFavoriteFolderComics(html);
    if (comics.isEmpty &&
        (html == null ||
            (!isEmptyFolderPage(html) && !isLoginRequiredPage(html)))) {
      final fallback = await fetch();
      if (!fallback.error) {
        final fallbackComics = parseFavoriteFolderComics(fallback.data);
        if (fallbackComics.isNotEmpty || html == null) {
          res = fallback;
          html = fallback.data;
          comics = fallbackComics;
        }
      }
    }
    if (html == null) {
      return Res(null, errorMessage: res.errorMessage);
    }
    try {
      if (comics.isEmpty && isLoginRequiredPage(html)) {
        return Res(null, errorMessage: "未登录或登录到期".tl);
      }
      if (comics.isEmpty &&
          !isEmptyFolderPage(html) &&
          !isLoginRequiredPage(html)) {
        LogManager.addLog(
            LogLevel.warning,
            "Data Analyse",
            "WNACG favorite folder page did not match a known card layout: "
                "${favoritePageShape(html)}");
      }
      return Res(comics, subData: favoriteFolderPages(html, page));
    } catch (e, s) {
      LogManager.addLog(
          LogLevel.error, "Data Analyse", "${safeNetworkError(e)}\n$s");
      return Res(null, errorMessage: e.toString());
    }
  }

  /// Mobile layout UA: the site serves its phone card markup to phone UAs.
  static const mobileUserAgent =
      "Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 "
      "(KHTML, like Gecko) Chrome/138.0.0.0 Mobile Safari/537.36";

  /// Whether the page explicitly says the folder has no favorites.
  static bool isEmptyFolderPage(String html) {
    final text = parse(html).body?.text ?? '';
    return text.contains('還沒有收藏') ||
        text.contains('还没有收藏') ||
        text.contains('暫無收藏') ||
        text.contains('暂无收藏');
  }

  /// Whether the page asks the visitor to log in instead of showing content.
  static bool isLoginRequiredPage(String html) {
    final text = parse(html).body?.text ?? '';
    return text.contains('您沒有權限') ||
        text.contains('您没有权限') ||
        text.contains('沒有權限') ||
        text.contains('没有权限');
  }

  /// Counts only structural markers; no titles, links, or account data.
  static String favoritePageShape(String html) {
    final document = parse(html);
    final anchors = document.querySelectorAll('a[href]');
    final gallery = anchors
        .where((a) => _comicLinkPattern.hasMatch(a.attributes['href'] ?? ''))
        .length;
    final images = document.querySelectorAll('img').length;
    final classes = <String>{};
    for (final node in document.querySelectorAll('div, section, article, li')) {
      final value = node.attributes['class'];
      if (value == null) continue;
      for (final name in value.split(RegExp(r'\s+'))) {
        if (name.isNotEmpty) classes.add(name);
      }
    }
    return "bytes=${html.length} anchors=${anchors.length} "
        "galleryLinks=$gallery images=$images "
        "hasAsTB=${classes.contains('asTB')} "
        "hasItemBox=${classes.contains('itemBox')} "
        "classes=${classes.take(40).join(',')}";
  }
}
