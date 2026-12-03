import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:dio/dio.dart';
import 'package:html/dom.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/cache_manager.dart';
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/network/cloudflare.dart';
import 'package:pica_comic/network/cookie_jar.dart';
import 'package:pica_comic/network/nhentai_network/tags.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/tools/extensions.dart';
import 'package:pica_comic/tools/time.dart';
import 'package:pica_comic/tools/translations.dart';
import '../app_dio.dart';
import '../http_client.dart';
import '../network_logging.dart';
import 'page_parser.dart';
import 'tag_query.dart';
import 'tag_settings.dart';
import 'tag_stack.dart';
import 'models.dart';
import 'login_api.dart';
import 'package:html/parser.dart';

export 'models.dart';

typedef _NhentaiAuthState = ({
  int generation,
  SingleInstanceCookieJar? cookieJar,
  String baseUrl,
  String? authorization,
  String? refreshToken,
});

class NhentaiNetwork {
  factory NhentaiNetwork() => _cache ?? (_cache = NhentaiNetwork._create());

  NhentaiNetwork._create();

  static const String accessTokenCookie = "access_token";
  static const String refreshTokenCookie = "refresh_token";
  static const String apiKeyCookie = "api_key";
  static const String authHeaderCookie = "authorization";
  static const String _authRefreshHeader = "Pica-Nh-Auth-Refresh";
  static const String _authRetriedExtra = "picaNhAuthRetried";
  static const String _authStateExtra = "picaNhAuthState";

  static NhentaiNetwork? _cache;

  SingleInstanceCookieJar? cookieJar;

  bool logged = false;
  int _authGeneration = 0;
  _NhentaiAuthState? _previousAuthState;
  _NhentaiAuthState? _refreshedAuthState;

  String baseUrl = "https://nhentai.net";

  late Dio dio;

  Future<void> _ensureReady() async {
    if (cookieJar == null) {
      await init();
    }
    await setNetworkProxy();
  }

  Future<void> init() async {
    _authGeneration++;
    _previousAuthState = null;
    _refreshedAuthState = null;
    cookieJar = SingleInstanceCookieJar.instance;
    logged = _hasStoredLogin();
    dio = logDio(BaseOptions(
      headers: {
        "Accept":
            "text/html,application/xhtml+xml,application/xml;q=0.9,image/avif,image/webp,image/apng,*/*;q=0.8,application/signed-exchange;v=b3;q=0.7",
        "Accept-Language": "zh-CN,zh-TW;q=0.9,zh;q=0.8,en-US;q=0.7,en;q=0.6",
        "Referer": "$baseUrl/",
      },
      validateStatus: (i) => i != null && i >= 200 && i < 400,
    ));
    dio.interceptors.add(_NhentaiCookieManager(this, cookieJar!));
    dio.interceptors.add(_NhentaiAuthInterceptor(this));
    dio.interceptors.add(CloudflareInterceptor());
  }

  void logout() {
    _authGeneration++;
    _previousAuthState = null;
    _refreshedAuthState = null;
    logged = false;
    cookieJar!.deleteUri(Uri.parse(baseUrl));
  }

  bool _hasStoredLogin() {
    final cookies = cookieJar?.loadForRequest(Uri.parse(baseUrl)) ?? const [];
    return cookies.any((cookie) =>
        {
          "sessionid",
          accessTokenCookie,
          refreshTokenCookie,
          apiKeyCookie,
          authHeaderCookie,
        }.contains(cookie.name.toLowerCase()) &&
        cookie.value.isNotEmpty);
  }

  String? _cookieValue(String name) {
    final cookies = cookieJar?.loadForRequest(Uri.parse(baseUrl)) ?? const [];
    for (final cookie in cookies) {
      if (cookie.name.toLowerCase() == name.toLowerCase() &&
          cookie.value.isNotEmpty) {
        return cookie.value;
      }
    }
    return null;
  }

  String? _decodeCookieValue(String name) {
    final value = _cookieValue(name);
    if (value == null) {
      return null;
    }
    try {
      return Uri.decodeComponent(value);
    } catch (_) {
      return value;
    }
  }

  String get _apiUserAgent {
    final ua = appdata.implicitData.length > 3 ? appdata.implicitData[3] : "";
    return ua.trim().isEmpty ? webUA : ua.trim();
  }

  String? _authorizationHeader() {
    final apiKey = _decodeCookieValue(apiKeyCookie);
    if (apiKey != null) {
      return "Key $apiKey";
    }

    final savedHeader = _decodeCookieValue(authHeaderCookie);
    if (savedHeader != null) {
      final lower = savedHeader.toLowerCase();
      if (lower.startsWith("key ") ||
          lower.startsWith("user ") ||
          lower.startsWith("bearer ")) {
        return savedHeader;
      }
      return "Key $savedHeader";
    }

    final accessToken = _decodeCookieValue(accessTokenCookie);
    if (accessToken != null) {
      return "User $accessToken";
    }
    return null;
  }

  _NhentaiAuthState get _authState => (
        generation: _authGeneration,
        cookieJar: cookieJar,
        baseUrl: baseUrl,
        authorization: _authorizationHeader(),
        refreshToken: _decodeCookieValue(refreshTokenCookie),
      );

  bool _wasRefreshed(Object? state) =>
      state == _previousAuthState &&
      _refreshedAuthState != null &&
      _refreshedAuthState == _authState;

  Future<bool> refreshAuthTokens() async => await _refreshAuthTokens() != null;

  Future<_NhentaiAuthState?> _refreshAuthTokens(
      [_NhentaiAuthState? expectedState]) async {
    final initialState =
        expectedState ?? (cookieJar == null ? null : _authState);
    await _ensureReady();
    final state = initialState ?? _authState;
    if (state != _authState) return null;
    final refreshToken = _decodeCookieValue(refreshTokenCookie);
    if (refreshToken == null) {
      return null;
    }
    try {
      final response = await dio.post(
        "$baseUrl/api/v2/auth/refresh",
        data: {
          refreshTokenCookie: refreshToken,
          "refreshToken": refreshToken,
          "refresh": refreshToken,
        },
        options: Options(
          headers: {_authRefreshHeader: "1"},
          extra: {_authStateExtra: state},
          contentType: Headers.jsonContentType,
          responseType: ResponseType.json,
          validateStatus: (i) => i != null && i >= 200 && i < 300,
        ),
      );
      if (state != _authState) return null;
      // Refresh cookies are persisted here after validating the session.
      cookieJar!.saveFromResponseCookieHeader(
          response.requestOptions.uri, response.headers["set-cookie"] ?? []);
      final data = _jsonData(response.data);
      var accessTokenReturned = false;
      if (data is Map) {
        accessTokenReturned = _saveTokenCookies(data);
      }
      for (final value in response.headers["set-cookie"] ?? const <String>[]) {
        final cookie = Cookie.fromSetCookieValue(value);
        if (cookie.name.toLowerCase() == accessTokenCookie &&
            cookie.value.isNotEmpty) {
          accessTokenReturned = true;
          break;
        }
      }
      logged = accessTokenReturned && _authorizationHeader() != null;
      if (!logged) return null;
      _previousAuthState = state;
      _refreshedAuthState = _authState;
      return _refreshedAuthState;
    } catch (e, s) {
      if (state != _authState) return null;
      LogManager.addLog(LogLevel.error, "Nhentai Auth",
          "refresh failed: ${safeNetworkError(e)}\n$s");
      return null;
    }
  }

  bool _saveTokenCookies(Map data) {
    bool saveToken(String name, List<String> aliases) {
      String value = "";
      for (final key in [name, ...aliases]) {
        final v = data[key];
        if (v != null && v.toString().isNotEmpty) {
          value = v.toString();
          break;
        }
      }
      final tokens = data["tokens"];
      if (value.isEmpty && tokens is Map) {
        for (final key in [name, ...aliases]) {
          final v = tokens[key];
          if (v != null && v.toString().isNotEmpty) {
            value = v.toString();
            break;
          }
        }
      }
      if (value.isEmpty) {
        return false;
      }
      final cookie = Cookie(name, value)
        ..domain = ".nhentai.net"
        ..path = "/";
      cookieJar?.saveFromResponse(Uri.parse(baseUrl), [cookie]);
      return true;
    }

    final accessTokenReturned =
        saveToken(accessTokenCookie, const ["accessToken", "access", "token"]);
    saveToken(refreshTokenCookie, const ["refreshToken", "refresh"]);
    return accessTokenReturned;
  }

  Future<Res<bool>> validateLogin() async {
    await _ensureReady();
    var state = _authState;
    if (_authorizationHeader() == null) {
      final refreshedState = await _refreshAuthTokens(state);
      if (refreshedState == null) {
        if (state == _authState) logged = false;
        return const Res(null, errorMessage: "missing auth token");
      }
      state = refreshedState;
    }
    final res = await _apiGet("$baseUrl/api/v2/user", authState: state);
    if (res.subData != _authState) {
      return const Res.error("Login session changed");
    }
    logged = res.success;
    return res.success ? const Res(true) : Res.fromErrorRes(res);
  }

  Future<void> loginWithPassword({
    required String username,
    required String password,
    required String captchaResponse,
    required CancelToken cancelToken,
  }) async {
    await _ensureReady();
    final state = _authState;
    final tokens = await NhentaiLoginApi(dio: dio, baseUrl: baseUrl).login(
      username: username,
      password: password,
      captchaResponse: captchaResponse,
      cancelToken: cancelToken,
    );
    if (cancelToken.isCancelled || state != _authState) {
      throw DioException(
        requestOptions: RequestOptions(path: '$baseUrl/api/v2/auth/login'),
        type: DioExceptionType.cancel,
        message: 'Login session changed',
      );
    }
    final clearance = _cookieValue('cf_clearance');
    final cookies = [
      for (final entry in {
        accessTokenCookie: tokens.accessToken,
        refreshTokenCookie: tokens.refreshToken,
        if (clearance != null) 'cf_clearance': clearance,
      }.entries)
        Cookie(entry.key, entry.value)
          ..domain = '.nhentai.net'
          ..path = '/',
    ];
    logout();
    cookieJar!.saveFromResponse(Uri.parse(baseUrl), cookies);
    logged = true;
  }

  Future<Res<String>> get(String url, [int redirects = 0]) async {
    await _ensureReady();
    try {
      var res =
          await dio.get<String>(url, options: Options(followRedirects: false));
      if ((res.statusCode == 301 ||
              res.statusCode == 302 ||
              res.statusCode == 307 ||
              res.statusCode == 308) &&
          redirects < 5) {
        var location = res.headers["Location"]?.first ??
            res.headers["location"]?.first ??
            "";
        if (location.isNotEmpty) {
          return get(
              Uri.parse(url).resolve(location).toString(), redirects + 1);
        }
      }
      return Res(res.data);
    } catch (e) {
      return Res(null, errorMessage: e.toString());
    }
  }

  Future<Res<String>> post(String url, dynamic data,
      [Map<String, String>? headers]) async {
    await _ensureReady();
    try {
      var res = await dio.post<String>(url,
          data: data, options: Options(headers: headers));
      return Res(res.data);
    } catch (e) {
      return Res(null, errorMessage: e.toString());
    }
  }

  Future<Res<dynamic>> _apiGet(String url,
      {_NhentaiAuthState? authState}) async {
    await _ensureReady();
    try {
      final res = await dio.get(
        url,
        options: Options(
          responseType: ResponseType.json,
          headers: {"Accept": "application/json"},
          extra: {if (authState != null) _authStateExtra: authState},
          validateStatus: (i) => i != null && i >= 200 && i < 300,
        ),
      );
      return Res(_jsonData(res.data),
          subData: res.requestOptions.extra[_authStateExtra]);
    } catch (e) {
      return Res(null,
          errorMessage: e.toString(),
          subData: e is DioException
              ? e.requestOptions.extra[_authStateExtra]
              : authState);
    }
  }

  Future<Res<dynamic>> _apiRequest(
    String method,
    String url, {
    dynamic data,
  }) async {
    await _ensureReady();
    try {
      final res = await dio.request(
        url,
        data: data,
        options: Options(
          method: method,
          responseType: ResponseType.json,
          headers: {"Accept": "application/json"},
          validateStatus: (i) => i != null && i >= 200 && i < 300,
        ),
      );
      return Res(_jsonData(res.data));
    } catch (e) {
      return Res(null, errorMessage: e.toString());
    }
  }

  dynamic _jsonData(dynamic data) {
    if (data is String) {
      try {
        return const JsonDecoder().convert(data);
      } catch (_) {
        return data;
      }
    }
    return data;
  }

  NhentaiComicBrief parseComic(Element comicDom,
      [Map<String, Set<String>>? tagIdsById]) {
    var img = comicDom.querySelector("a > img")!.attributes["src"]!;
    var name = comicDom.querySelector("div.caption")!.text;
    var id = comicDom.querySelector("a")!.attributes["href"]!.nums;
    final tagIds =
        nhentaiCardTagIds(comicDom, tagIdsById?[id] ?? const <String>{});
    final lang = nhentaiLanguage(tagIds);
    final tagsRes = <String>[
      for (final tag in tagIds)
        if (nhentaiTags[tag] case final String name) name,
    ];
    final pages = int.tryParse(comicDom.attributes["data-pages"] ?? "");
    return NhentaiComicBrief(name, img, id, lang, tagsRes, pages);
  }

  Map<String, dynamic>? _asMap(dynamic value) {
    if (value is Map<String, dynamic>) {
      return value;
    }
    if (value is Map) {
      return Map<String, dynamic>.from(value);
    }
    return null;
  }

  List? _asList(dynamic value) => value is List ? value : null;

  int _readInt(dynamic value) {
    if (value is int) {
      return value;
    }
    if (value is num) {
      return value.toInt();
    }
    if (value is String) {
      return int.tryParse(value) ?? 0;
    }
    return 0;
  }

  String _readString(dynamic value) => value?.toString() ?? "";

  String _readTitle(Map<String, dynamic> gallery) {
    final englishTitle = _readString(gallery["english_title"]);
    if (englishTitle.isNotEmpty) {
      return englishTitle;
    }
    final japaneseTitle = _readString(gallery["japanese_title"]);
    if (japaneseTitle.isNotEmpty) {
      return japaneseTitle;
    }
    final title = _asMap(gallery["title"]);
    if (title == null) {
      return "";
    }
    for (final key in const ["english", "pretty", "japanese"]) {
      final value = _readString(title[key]);
      if (value.isNotEmpty) {
        return value;
      }
    }
    return "";
  }

  String _readSubTitle(Map<String, dynamic> gallery) {
    final title = _asMap(gallery["title"]);
    if (title == null) {
      return "";
    }
    final pretty = _readString(title["pretty"]);
    final english = _readString(title["english"]);
    if (pretty.isNotEmpty && pretty != english) {
      return pretty;
    }
    return _readString(title["japanese"]);
  }

  String _readImagePath(dynamic image) {
    if (image is String) {
      return image;
    }
    final imageMap = _asMap(image);
    if (imageMap == null) {
      return "";
    }
    for (final key in const ["path", "url", "thumbnail"]) {
      final value = _readString(imageMap[key]);
      if (value.isNotEmpty) {
        return value;
      }
    }
    return "";
  }

  String _readThumbnailPath(Map<String, dynamic> gallery) {
    final thumbnail = _readImagePath(gallery["thumbnail"]);
    if (thumbnail.isNotEmpty) {
      return thumbnail;
    }
    final cover = _readImagePath(gallery["cover"]);
    if (cover.isNotEmpty) {
      return cover;
    }
    final pages = _asList(gallery["pages"]);
    if (pages != null && pages.isNotEmpty) {
      return _readImagePath(pages.first);
    }
    return "";
  }

  String _remoteImageUrl(String subdomain, String path) {
    if (path.isEmpty) {
      return "";
    }
    if (path.startsWith("http://") || path.startsWith("https://")) {
      return path;
    }
    final normalizedPath = path.startsWith("/") ? path.substring(1) : path;
    return "https://$subdomain.${Uri.parse(baseUrl).host}/$normalizedPath";
  }

  int _parseMediaId(String path) {
    final start = path.indexOf("galleries/");
    if (start < 0) {
      return 0;
    }
    final idStart = start + "galleries/".length;
    final idEnd = path.indexOf("/", idStart);
    if (idEnd < 0) {
      return 0;
    }
    return int.tryParse(path.substring(idStart, idEnd)) ?? 0;
  }

  String _extensionFromPath(String path) {
    final lower = path.toLowerCase();
    if (lower.endsWith(".gif")) {
      return "gif";
    }
    if (lower.endsWith(".png")) {
      return "png";
    }
    if (lower.endsWith(".webp")) {
      return "webp";
    }
    if (lower.endsWith(".avif")) {
      return "avif";
    }
    return "jpg";
  }

  String _extensionFromImage(dynamic image, String path) {
    if (path.isNotEmpty) {
      return _extensionFromPath(path);
    }
    final imageMap = _asMap(image);
    final type = _readString(imageMap?["t"]);
    if (type.isEmpty) {
      return "jpg";
    }
    return switch (type[0]) {
      "g" => "gif",
      "p" => "png",
      "w" => "webp",
      "a" => "avif",
      _ => "jpg",
    };
  }

  String _fallbackImageUrl(
    String subdomain,
    int mediaId,
    String name,
    String ext,
  ) {
    if (mediaId <= 0) {
      return "";
    }
    return "https://$subdomain.${Uri.parse(baseUrl).host}/galleries/$mediaId/$name.$ext";
  }

  Map<String, List<String>> _readTagGroups(Map<String, dynamic> gallery) {
    final res = <String, List<String>>{};
    final tags = _asList(gallery["tags"]);
    if (tags == null) {
      return res;
    }
    for (final item in tags) {
      final tag = _asMap(item);
      if (tag == null) {
        continue;
      }
      final name = _readString(tag["name"]);
      if (name.isEmpty) {
        continue;
      }
      final type = _readString(tag["type"]);
      final key = switch (type) {
        "artist" => "Artists",
        "category" => "Categories",
        "character" => "Characters",
        "group" => "Groups",
        "language" => "Languages",
        "parody" => "Parodies",
        _ => "Tags",
      };
      res.putIfAbsent(key, () => []).add(name);
    }
    return res;
  }

  String _readLang(Map<String, List<String>> tags) {
    final languages = tags["Languages"] ?? const <String>[];
    final value = languages.join(" ").toLowerCase();
    if (value.contains("chinese")) {
      return "中文";
    }
    if (value.contains("japanese")) {
      return "日本語";
    }
    if (value.contains("english")) {
      return "English";
    }
    return "Unknown";
  }

  String _readLangFromTagIds(dynamic value) {
    final ids = value is List
        ? value.map((item) => item.toString()).toSet()
        : value is String
            ? value.split(RegExp(r"\s+")).toSet()
            : const <String>{};
    if (ids.contains("29963")) {
      return "中文";
    }
    if (ids.contains("6346")) {
      return "日本語";
    }
    if (ids.contains("12227")) {
      return "English";
    }
    return "Unknown";
  }

  NhentaiComicBrief? _parseApiComic(dynamic raw) {
    var gallery = _asMap(raw);
    if (gallery == null) {
      return null;
    }
    gallery = _asMap(gallery["gallery"]) ?? gallery;
    final id = _readInt(gallery["id"]);
    if (id <= 0) {
      return null;
    }
    final title = _readTitle(gallery);
    var thumbnailPath = _readThumbnailPath(gallery);
    var mediaId = _readInt(gallery["media_id"]);
    if (mediaId <= 0) {
      mediaId = _parseMediaId(thumbnailPath);
    }
    final cover = _remoteImageUrl("t", thumbnailPath).isNotEmpty
        ? _remoteImageUrl("t", thumbnailPath)
        : _fallbackImageUrl("t", mediaId, "thumb",
            _extensionFromImage(gallery["thumbnail"], thumbnailPath));
    final tagGroups = _readTagGroups(gallery);
    final tags = tagGroups.values.expand((e) => e).toList();
    final language = tagGroups.containsKey("Languages")
        ? _readLang(tagGroups)
        : _readLangFromTagIds(gallery["tag_ids"]);
    final pageCount = _readInt(gallery["num_pages"]);
    return NhentaiComicBrief(title, cover, id.toString(), language, tags,
        pageCount > 0 ? pageCount : null);
  }

  List<NhentaiComicBrief> _parseApiComicList(dynamic payload) {
    final items = _findApiList(payload);
    if (items == null) {
      return const [];
    }
    return removeNullValue(
      items.map((item) => _parseApiComic(item)).toList(),
    );
  }

  List? _findApiList(dynamic payload) {
    if (payload is List) {
      return payload;
    }
    final map = _asMap(payload);
    if (map == null) {
      return null;
    }
    for (final key in const [
      "result",
      "galleries",
      "favorites",
      "items",
      "data"
    ]) {
      final value = _asList(map[key]);
      if (value != null) {
        return value;
      }
    }
    return null;
  }

  int? _apiPageCount(dynamic payload) {
    final map = _asMap(payload);
    if (map == null) return null;
    final pageCount = _readInt(map["num_pages"]);
    if (pageCount > 0) {
      return pageCount;
    }
    final total = _readInt(map["total"]);
    final perPage = _readInt(map["per_page"]);
    if (total > 0 && perPage > 0) {
      return (total / perPage).ceil();
    }
    return null;
  }

  String _sortApiValue(NhentaiSort sort) => switch (sort) {
        NhentaiSort.recent => "",
        NhentaiSort.popularToday => "popular-today",
        NhentaiSort.popularWeek => "popular-week",
        NhentaiSort.popularMonth => "popular-month",
        NhentaiSort.popularAll => "popular",
      };

  String? _configuredLanguage() {
    final index = int.tryParse(appdata.settings[69]) ?? 0;
    if (index < 1 || index > 3) {
      return null;
    }
    return const ["chinese", "english", "japanese"][index - 1];
  }

  NhentaiComic? _parseApiComicInfo(dynamic payload, String originalId) {
    final root = _asMap(payload);
    if (root == null) {
      return null;
    }
    final gallery = _asMap(root["gallery"]) ?? root;
    final id = _readInt(gallery["id"]);
    if (id <= 0 && originalId.isNotEmpty) {
      return null;
    }

    final title = _readTitle(gallery);
    final subTitle = _readSubTitle(gallery);
    final coverPath = _readImagePath(gallery["cover"]);
    final thumbnailPath = _readThumbnailPath(gallery);
    var mediaId = _readInt(gallery["media_id"]);
    if (mediaId <= 0) {
      mediaId = _parseMediaId(coverPath.isNotEmpty ? coverPath : thumbnailPath);
    }
    final cover = _remoteImageUrl("t", coverPath).isNotEmpty
        ? _remoteImageUrl("t", coverPath)
        : _fallbackImageUrl("t", mediaId, "cover",
            _extensionFromImage(gallery["cover"], coverPath));
    final tags = _readTagGroups(gallery);
    final apiPageCount = _readInt(gallery["num_pages"]);
    final apiPages = _asList(gallery["pages"]);
    final pageCount = apiPageCount > 0 ? apiPageCount : apiPages?.length;
    final favorite = logged &&
        (gallery["favorite"] == true ||
            gallery["is_favorite"] == true ||
            gallery["is_favorited"] == true);
    final thumbnails = _parseApiThumbnails(gallery, mediaId);
    final recommendations =
        _parseApiComicList(gallery["related"] ?? root["related"]);
    return NhentaiComic(
      id <= 0 ? originalId : id.toString(),
      title,
      subTitle,
      cover,
      tags,
      favorite,
      thumbnails,
      recommendations,
      "",
      pages: pageCount != null && pageCount > 0 ? pageCount : null,
    );
  }

  List<String> _parseApiThumbnails(Map<String, dynamic> gallery, int mediaId) {
    final pages = _asList(gallery["pages"]);
    if (pages == null) {
      return const [];
    }
    final res = <String>[];
    for (var i = 0; i < pages.length; i++) {
      final page = _asMap(pages[i]);
      if (page == null) {
        continue;
      }
      final thumbnailPath = _readImagePath(page["thumbnail"]);
      if (thumbnailPath.isNotEmpty) {
        res.add(_remoteImageUrl("t", thumbnailPath));
        continue;
      }
      final pagePath = _readImagePath(page);
      final ext = _extensionFromImage(page, pagePath);
      res.add(_fallbackImageUrl("t", mediaId, "${i + 1}t", ext));
    }
    return res.where((e) => e.isNotEmpty).toList();
  }

  List<String> _parseApiImages(dynamic payload) {
    var gallery = _asMap(payload);
    if (gallery == null) {
      return const [];
    }
    gallery = _asMap(gallery["gallery"]) ?? gallery;
    final pages = _asList(gallery["pages"]);
    if (pages == null) {
      return const [];
    }
    var mediaId = _readInt(gallery["media_id"]);
    final res = <String>[];
    for (var i = 0; i < pages.length; i++) {
      final page = _asMap(pages[i]);
      if (page == null) {
        continue;
      }
      final pagePath = _readImagePath(page);
      if (pagePath.isNotEmpty) {
        res.add(_remoteImageUrl("i", pagePath));
        continue;
      }
      if (mediaId <= 0) {
        mediaId = _parseMediaId(pagePath);
      }
      final ext = _extensionFromImage(page, pagePath);
      final fallback = _fallbackImageUrl("i", mediaId, "${i + 1}", ext);
      if (fallback.isNotEmpty) {
        res.add(fallback);
      }
    }
    return res;
  }

  String _categoryPathToQuery(String path) {
    final terms = nhentaiTermsFromParam(path);
    if (terms == null) return "";
    return NhentaiTagQuery(terms: terms).toQuery();
  }

  int _lastHtmlPage(Document document, int currentPage) {
    var lastPage = currentPage;
    for (final link
        in document.querySelectorAll("section.pagination a[href]")) {
      final href = link.attributes["href"];
      final page =
          int.tryParse(Uri.tryParse(href ?? "")?.queryParameters["page"] ?? "");
      if (page != null && page > lastPage) lastPage = page;
    }
    return lastPage;
  }

  List<T> removeNullValue<T extends Object>(List<T?> list) {
    while (list.remove(null)) {}
    return List.from(list);
  }

  Future<Res<NhentaiHomePageData>> getHomePage([int? page]) async {
    final language = _configuredLanguage();
    final apiUrl = Uri.parse(language == null
            ? "$baseUrl/api/v2/galleries"
            : "$baseUrl/api/v2/search")
        .replace(
      queryParameters: {
        if (language != null) "query": "language:$language",
        if (page != null && page != 1) "page": page.toString(),
      },
    ).toString();
    final apiRes = await _apiGet(apiUrl);
    final apiItems = _findApiList(apiRes.dataOrNull);
    if (apiRes.success && apiItems != null) {
      return Res(NhentaiHomePageData(
        const [],
        _parseApiComicList(apiRes.data),
        page: page ?? 1,
        totalPages: _apiPageCount(apiRes.data),
      ));
    }

    var url = baseUrl;
    if (language != null) {
      url = "$baseUrl/search?q=${Uri.encodeComponent("language:$language")}";
      if (page != null && page != 1) {
        url += "&page=$page";
      }
    } else if (page != null && page != 1) {
      url = "$url?page=$page";
    }
    var res = await get(url);
    if (res.error) {
      return Res.fromErrorRes(res);
    }
    try {
      var document = parse(res.data);
      final tagIdsById = nhentaiTagIdsFromFetchedData(document);
      List<Element> popularDoms;
      if (language == null && url == baseUrl) {
        popularDoms = document.querySelectorAll(
            "div.container.index-container.index-popular > div.gallery");
      } else {
        popularDoms = const [];
      }
      var latest = language == null
          ? document
              .querySelectorAll("div.container.index-container > div.gallery")
          : document.querySelectorAll("div.gallery");
      final comics = removeNullValue(List.generate(
          latest.length - popularDoms.length,
          (index) =>
              parseComic(latest[index + popularDoms.length], tagIdsById)));
      final lastPage = int.tryParse(document
              .querySelector("section.pagination > a.last")
              ?.attributes["href"]
              ?.nums ??
          "");

      return Res(NhentaiHomePageData(
        removeNullValue(List.generate(popularDoms.length,
            (index) => parseComic(popularDoms[index], tagIdsById))),
        comics,
        page: page ?? 1,
        totalPages: lastPage ??
            (comics.isEmpty
                ? (page != null && page > 1 ? page - 1 : page ?? 1)
                : null),
      ));
    } catch (e, s) {
      LogManager.addLog(
          LogLevel.error, "Data Analyse", "${safeNetworkError(e)}\n$s");
      return Res(null, errorMessage: "Failed to Parse Data: $e");
    }
  }

  Future<Res<bool>> loadMoreHomePageData(NhentaiHomePageData data) async {
    if (data.totalPages != null && data.page >= data.totalPages!) {
      return const Res(false);
    }
    final nextPage = data.page + 1;
    final language = _configuredLanguage();
    final apiUrl = Uri.parse(language == null
            ? "$baseUrl/api/v2/galleries"
            : "$baseUrl/api/v2/search")
        .replace(
      queryParameters: {
        if (language != null) "query": "language:$language",
        "page": nextPage.toString(),
      },
    ).toString();
    final apiRes = await _apiGet(apiUrl);
    final apiItems = _findApiList(apiRes.dataOrNull);
    if (apiRes.success && apiItems != null) {
      final comics = _parseApiComicList(apiRes.data);
      final pageCount = _apiPageCount(apiRes.data);
      if (comics.isEmpty) {
        if (data.totalPages == null || data.totalPages! > data.page) {
          data.totalPages = data.page;
        }
        return const Res(false);
      }
      if (pageCount != null) data.totalPages = pageCount;
      data.latest.addAll(comics);
      data.page = nextPage;
      return const Res(true);
    }

    final fallbackUrl = language == null
        ? "$baseUrl?page=${data.page + 1}"
        : "$baseUrl/search?q=${Uri.encodeComponent("language:$language")}&page=$nextPage";
    var res = await get(fallbackUrl);
    if (res.error) {
      return Res.fromErrorRes(res);
    }
    try {
      var document = parse(res.data);
      final tagIdsById = nhentaiTagIdsFromFetchedData(document);

      var latest = document.querySelectorAll("div.gallery");

      final comics = removeNullValue(List.generate(
          latest.length, (index) => parseComic(latest[index], tagIdsById)));
      final lastPage = int.tryParse(document
              .querySelector("section.pagination > a.last")
              ?.attributes["href"]
              ?.nums ??
          "");
      if (comics.isEmpty) {
        if (data.totalPages == null || data.totalPages! > data.page) {
          data.totalPages = data.page;
        }
        return const Res(false);
      }
      if (lastPage != null) data.totalPages = lastPage;
      data.latest.addAll(comics);

      data.page++;

      return const Res(true);
    } catch (e, s) {
      LogManager.addLog(
          LogLevel.error, "Data Analyse", "${safeNetworkError(e)}\n$s");
      return Res(null, errorMessage: "Failed to Parse Data: $e");
    }
  }

  Future<Res<List<NhentaiComicBrief>>> _search(
      String keyword, int page, NhentaiSort sort,
      {int? languageIndex, bool browseAll = false}) async {
    keyword = NhentaiTagSettings.searchQuery(
        keyword, languageIndex ?? int.tryParse(appdata.settings[69]) ?? 0);
    final listAll = browseAll && keyword.isEmpty && sort == NhentaiSort.recent;
    // Popularity searches need nonempty text; a space matches all galleries.
    if (browseAll && keyword.isEmpty && !listAll) keyword = ' ';
    final queryParameters = {
      if (!listAll) "query": keyword,
      "page": page.toString(),
    };
    final sortValue = _sortApiValue(sort);
    if (sortValue.isNotEmpty) {
      queryParameters["sort"] = sortValue;
    }
    final apiUrl =
        Uri.parse("$baseUrl/api/v2/${listAll ? 'galleries' : 'search'}")
            .replace(
              queryParameters: queryParameters,
            )
            .toString();
    final apiRes = await _apiGet(apiUrl);
    final apiItems = _findApiList(apiRes.dataOrNull);
    if (apiRes.success && apiItems != null) {
      return Res(
        _parseApiComicList(apiRes.data),
        subData: _apiPageCount(apiRes.data),
      );
    }

    final fallbackUrl = Uri.parse(listAll ? "$baseUrl/" : "$baseUrl/search/")
        .replace(queryParameters: {
      if (!listAll) "q": keyword,
      "page": page.toString(),
      if (sort.value.isNotEmpty) "sort": sort.value.substring("&sort=".length),
    }).toString();
    var res = await get(fallbackUrl);
    if (res.error) return Res.fromErrorRes(res);
    try {
      var document = parse(res.data);
      final tagIdsById = nhentaiTagIdsFromFetchedData(document);

      var comicDoms = document
          .querySelectorAll("div.gallery")
          .where((element) =>
              !listAll ||
              element.parent?.classes.contains('index-popular') != true)
          .toList();
      final lastPage = _lastHtmlPage(document, page);

      if (comicDoms.isEmpty) return const Res([], subData: 0);

      return Res(
          removeNullValue(List.generate(comicDoms.length,
              (index) => parseComic(comicDoms[index], tagIdsById))),
          subData: lastPage);
    } catch (e, s) {
      LogManager.addLog(
          LogLevel.error, "Data Analyse", "${safeNetworkError(e)}\n$s");
      return Res(null, errorMessage: "Failed to Parse Data: $e");
    }
  }

  Future<Res<List<NhentaiComicBrief>>> search(String keyword, int page,
      [NhentaiSort sort = NhentaiSort.recent]) async {
    return _search(keyword, page, sort);
  }

  Future<Res<List<NhentaiComicBrief>>> searchWithLanguage(
          String keyword, int page, NhentaiSort sort, int languageIndex) =>
      _search(keyword, page, sort, languageIndex: languageIndex);

  Future<Res<List<NhentaiComicBrief>>> getAllComics(
          int page, NhentaiSort sort) =>
      _search('', page, sort, languageIndex: 0, browseAll: true);

  Future<Res<NhentaiComic>> getComicInfo(String id) async {
    final apiUrl = id == ""
        ? "$baseUrl/api/v2/galleries/random"
        : "$baseUrl/api/v2/galleries/$id?include=comments%2Crelated";
    final apiRes = await _apiGet(apiUrl);
    if (apiRes.success) {
      final comic = _parseApiComicInfo(apiRes.data, id);
      if (comic != null) {
        return Res(comic);
      }
    }

    Res<String> res;
    if (id == "") {
      res = await get("$baseUrl/random");
      if (res.error) {
        return Res.fromErrorRes(res);
      }
    } else {
      res = await get("$baseUrl/g/$id/");
    }
    if (res.error) {
      return Res.fromErrorRes(res);
    }
    try {
      String combineSpans(Element? title) {
        var res = "";
        for (var span in title?.children ?? []) {
          res += span.text;
        }
        return res;
      }

      var document = parse(res.data);
      final tagIdsById = nhentaiTagIdsFromFetchedData(document);

      id = id == "" ? document.querySelector("h3#gallery_id")!.text.nums : id;

      var cover =
          document.querySelector("div#cover > a > img")!.attributes["src"]!;

      var title = combineSpans(document.querySelector("h1.title")!);

      var subTitle = combineSpans(document.querySelector("h2.title"));

      Map<String, List<String>> tags = {};
      for (var field in document.querySelectorAll("div.tag-container")) {
        var fieldName =
            field.firstChild!.text!.removeAllBlank.replaceLast(":", "");
        if (fieldName == "Uploaded") {
          var timeStr = document.querySelector("time")?.attributes["datetime"];
          if (timeStr != null) {
            tags["时间".tl] = [timeToString(DateTime.parse(timeStr))];
            continue;
          }
        }
        tags[fieldName] = [];
        for (var span in field.querySelectorAll("span.name")) {
          tags[fieldName]!.add(span.text);
        }
      }

      final favorite = logged && nhentaiFavoriteState(document, id);

      var thumbnails = <String>[];
      for (var t in document.querySelectorAll("a.gallerythumb > img")) {
        thumbnails.add(t.attributes["src"]!);
      }
      final pageCount = int.tryParse(tags["Pages"]?.firstOrNull ?? "");
      final pages = pageCount != null && pageCount > 0 ? pageCount : null;

      var recommendations = <NhentaiComicBrief>[];
      for (var comic in document.querySelectorAll("div.gallery")) {
        var c = parseComic(comic, tagIdsById);
        recommendations.add(c);
      }
      String token = "";
      try {
        var script = document
            .querySelectorAll("script")
            .firstWhere((element) => element.text.contains("csrf_token"))
            .text;
        token = script.split("csrf_token: \"")[1].split("\",")[0];
      } catch (e) {
        // ignore
      }

      return Res(NhentaiComic(id, title, subTitle, cover, tags, favorite,
          thumbnails, recommendations, token,
          pages: pages));
    } catch (e, s) {
      LogManager.addLog(
          LogLevel.error, "Data Analyse", "${safeNetworkError(e)}\n$s");
      return Res(null, errorMessage: "Failed to Parse Data: $e");
    }
  }

  Future<Res<List<NhentaiComment>>> getComments(String id) async {
    var res = await get("$baseUrl/api/gallery/$id/comments");
    if (res.error) {
      return Res.fromErrorRes(res);
    }
    try {
      var json = const JsonDecoder().convert(res.data);
      var comments = <NhentaiComment>[];
      for (var c in json) {
        comments.add(NhentaiComment(
            c["poster"]["username"],
            "https://i3.nhentai.net/${c["poster"]["avatar_url"]}",
            c["body"],
            c["post_date"]));
      }
      return Res(comments);
    } catch (e, s) {
      LogManager.addLog(
          LogLevel.error, "Data Analyse", "${safeNetworkError(e)}\n$s");
      return Res(null, errorMessage: "Failed to Parse Data: $e");
    }
  }

  String _readerPagesKey(String id) => 'nhentai-reader-pages:$baseUrl:$id';

  Future<List<String>?> _readReaderPages(String key) async {
    try {
      final path = await CacheManager().findCache(key);
      if (path == null) return null;
      final data = jsonDecode(await File(path).readAsString());
      if (data is List &&
          data.isNotEmpty &&
          data.every((value) {
            if (value is! String) return false;
            final uri = Uri.tryParse(value);
            return uri != null &&
                const {'http', 'https'}.contains(uri.scheme) &&
                uri.host.isNotEmpty;
          })) {
        return data.cast<String>().toList();
      }
    } catch (error) {
      Log.warning(
          'Nhentai Cache', 'Page list read failed: ${error.runtimeType}');
    }
    return null;
  }

  Future<void> _cacheReaderPages(String key, List<String> images) async {
    if (images.isEmpty) return;
    try {
      await CacheManager()
          .writeCache(key, Uint8List.fromList(utf8.encode(jsonEncode(images))));
    } catch (error) {
      Log.warning(
          'Nhentai Cache', 'Page list write failed: ${error.runtimeType}');
    }
  }

  Future<Res<List<String>>> getImages(String id) async {
    final cacheKey = _readerPagesKey(id);
    final cached = await _readReaderPages(cacheKey);
    if (cached != null) return Res(cached);
    final apiRes = await _apiGet("$baseUrl/api/v2/galleries/$id");
    if (apiRes.success) {
      final images = _parseApiImages(apiRes.data);
      if (images.isNotEmpty) {
        await _cacheReaderPages(cacheKey, images);
        return Res(images);
      }
    }

    var res = await get("$baseUrl/g/$id/1/");
    if (res.error) {
      return Res.fromErrorRes(res);
    }
    try {
      var document = parse(res.data);
      var scripts = document.querySelectorAll("script");

      var script = scripts
          .firstWhere((element) => element.text.contains("media_id"))
          .text;

      var galleryData = json.decode(json.decode(script)["body"]);

      var url = document
          .querySelector("#image-container > a > img")!
          .attributes["src"]!;

      final imageBaseUrl = url.split('/galleries')[0];

      var images = <String>[];
      final pages = galleryData["pages"];
      if (pages is! List) {
        return const Res.error("图片列表为空");
      }
      for (var image in pages) {
        if (image is! Map) continue;
        final path = image["path"]?.toString().trim() ?? "";
        if (path.isEmpty) continue;
        final parsed = Uri.tryParse(path);
        images.add(parsed?.hasScheme == true
            ? path
            : Uri.parse("$imageBaseUrl/").resolve(path).toString());
      }

      if (images.isEmpty) {
        return const Res.error("图片列表为空");
      }

      await _cacheReaderPages(cacheKey, images);
      return Res(images);
    } catch (e, s) {
      LogManager.addLog(
          LogLevel.error, "Data Analyse", "${safeNetworkError(e)}\n$s");
      return Res(null, errorMessage: "Failed to Parse Data: $e");
    }
  }

  // 一页 25 个
  Future<Res<List<NhentaiComicBrief>>> getFavorites(int page,
      {String? query}) async {
    if (!logged && !_hasStoredLogin()) {
      return const Res(null, errorMessage: "login required");
    }
    if (_authorizationHeader() == null && !await refreshAuthTokens()) {
      return const Res(null, errorMessage: "login required");
    }
    final keyword = query?.trim() ?? '';
    final parameters = {'page': '$page', if (keyword.isNotEmpty) 'q': keyword};
    final apiUrl = Uri.parse("$baseUrl/api/v2/favorites")
        .replace(queryParameters: parameters).toString();
    final apiRes = await _apiGet(apiUrl);
    final apiItems = _findApiList(apiRes.dataOrNull);
    if (apiRes.success && apiItems != null) {
      logged = true;
      return Res(
        _parseApiComicList(apiRes.data),
        subData: _apiPageCount(apiRes.data),
      );
    }
    if (apiRes.error) {
      return Res.fromErrorRes(apiRes);
    }

    final url = Uri.parse("$baseUrl/user/favorites")
        .replace(queryParameters: parameters);
    var res = await get(url.toString());
    if (res.error) {
      return Res.fromErrorRes(res);
    }
    try {
      var document = parse(res.data);
      final tagIdsById = nhentaiTagIdsFromFetchedData(document);
      var comics = document.querySelectorAll("div.gallery");
      final lastLink = document
          .querySelector("section.pagination > a.last")
          ?.attributes["href"];
      final lastPage = lastLink == null ? null :
          int.tryParse(Uri.tryParse(lastLink)?.queryParameters['page'] ?? '');
      final hasNext = document.querySelector("section.pagination a.next") != null;
      return Res(
          removeNullValue(List.generate(
              comics.length, (index) => parseComic(comics[index], tagIdsById))),
          subData: lastPage ?? (hasNext ? null : page));
    } catch (e, s) {
      LogManager.addLog(
          LogLevel.error, "Data Analyse", "${safeNetworkError(e)}\n$s");
      return Res(null, errorMessage: "Failed to Parse Data: $e");
    }
  }

  Future<Res<bool>> favoriteComic(String id, String token) async {
    if (_authorizationHeader() == null && !await refreshAuthTokens()) {
      return const Res(null, errorMessage: "login required");
    }
    var res =
        await _apiRequest("POST", "$baseUrl/api/v2/galleries/$id/favorite");
    if (res.error) {
      return Res.fromErrorRes(res);
    } else {
      return const Res(true);
    }
  }

  Future<Res<bool>> unfavoriteComic(String id, String token) async {
    if (_authorizationHeader() == null && !await refreshAuthTokens()) {
      return const Res(null, errorMessage: "login required");
    }
    var res =
        await _apiRequest("DELETE", "$baseUrl/api/v2/galleries/$id/favorite");
    if (res.error) {
      return Res.fromErrorRes(res);
    } else {
      return const Res(true);
    }
  }

  Future<Res<List<NhentaiComicBrief>>> getCategoryComics(
      String path, int page, NhentaiSort sort) async {
    final query = _categoryPathToQuery(path);
    if (query.isNotEmpty) {
      return _search(query, page, sort);
    }

    var param = switch (sort) {
      NhentaiSort.recent => '/',
      NhentaiSort.popularToday => '/popular-today',
      NhentaiSort.popularWeek => '/popular-week',
      NhentaiSort.popularMonth => '/popular-month',
      NhentaiSort.popularAll => '/popular'
    };
    var res = await get("$baseUrl$path$param?page=$page");
    if (res.error) {
      return Res.fromErrorRes(res);
    }
    try {
      var document = parse(res.data);
      final tagIdsById = nhentaiTagIdsFromFetchedData(document);

      var comicDoms = document.querySelectorAll("div.gallery");

      var lastPagination = document
          .querySelector("section.pagination > a.last")
          ?.attributes["href"]
          ?.nums;

      if (comicDoms.isEmpty) {
        return const Res([], subData: 0);
      }

      return Res(
          removeNullValue(List.generate(comicDoms.length,
              (index) => parseComic(comicDoms[index], tagIdsById))),
          subData: lastPagination == null ? 1 : int.parse(lastPagination));
    } catch (e, s) {
      LogManager.addLog(
          LogLevel.error, "Data Analyse", "${safeNetworkError(e)}\n$s");
      return Res(null, errorMessage: "Failed to Parse Data: $e");
    }
  }
}

enum NhentaiSort {
  recent(""),
  popularToday("&sort=popular-today"),
  popularWeek("&sort=popular-week"),
  popularMonth("&sort=popular-month"),
  popularAll("&sort=popular");

  final String value;

  const NhentaiSort(this.value);

  static NhentaiSort fromValue(String value) {
    switch (value) {
      case "":
        return NhentaiSort.recent;
      case "&sort=popular-today":
        return NhentaiSort.popularToday;
      case "&sort=popular-week":
        return NhentaiSort.popularWeek;
      case "&sort=popular-month":
        return NhentaiSort.popularMonth;
      case "&sort=popular":
        return NhentaiSort.popularAll;
      default:
        return NhentaiSort.recent;
    }
  }
}

class _NhentaiCookieManager extends CookieManagerSql {
  _NhentaiCookieManager(this.network, super.cookieJar);

  final NhentaiNetwork network;

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    if (options.uri.path.startsWith("/api/v2/")) {
      final state = options.extra.putIfAbsent(
          NhentaiNetwork._authStateExtra, () => network._authState);
      if (state != network._authState) {
        if (!options.uri.path.startsWith("/api/v2/auth/refresh") &&
            network._wasRefreshed(state)) {
          options.extra[NhentaiNetwork._authStateExtra] = network._authState;
          options.headers.remove("Authorization");
        } else {
          handler.reject(_sessionChanged(options));
          return;
        }
      }
    }
    super.onRequest(options, handler);
  }

  @override
  void onResponse(Response response, ResponseInterceptorHandler handler) {
    final options = response.requestOptions;
    if (options.extra.containsKey(NhentaiNetwork._authStateExtra) &&
        options.extra[NhentaiNetwork._authStateExtra] != network._authState) {
      if (network
          ._wasRefreshed(options.extra[NhentaiNetwork._authStateExtra])) {
        options.extra[NhentaiNetwork._authStateExtra] = network._authState;
        handler.next(response);
        return;
      }
      handler.reject(_sessionChanged(options));
      return;
    }
    if (options.uri.path.startsWith("/api/v2/auth/refresh") ||
        options.uri.path == "/api/v2/auth/login") {
      handler.next(response);
      return;
    }
    cookieJar.saveFromResponseCookieHeader(
        options.uri, response.headers["set-cookie"] ?? []);
    if (options.extra.containsKey(NhentaiNetwork._authStateExtra)) {
      options.extra[NhentaiNetwork._authStateExtra] = network._authState;
    }
    handler.next(response);
  }

  DioException _sessionChanged(RequestOptions options) => DioException(
        requestOptions: options,
        type: DioExceptionType.cancel,
        message: "Login session changed",
      );
}

class _NhentaiAuthInterceptor extends Interceptor {
  final NhentaiNetwork network;
  Future<_NhentaiAuthState?>? _refreshing;
  _NhentaiAuthState? _refreshingState;

  _NhentaiAuthInterceptor(this.network);

  bool _isApiV2(Uri uri) => uri.path.startsWith("/api/v2/");

  bool _isRefresh(RequestOptions options) =>
      options.headers[NhentaiNetwork._authRefreshHeader] != null ||
      options.uri.path.startsWith("/api/v2/auth/refresh");

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    if (_isApiV2(options.uri)) {
      options.headers["Accept"] = "application/json";
      options.headers["User-Agent"] = network._apiUserAgent;
      if (options.uri.path == "/api/v2/auth/login") {
        options.headers.remove("Authorization");
      } else if (!_isRefresh(options) && options.headers["Authorization"] == null) {
        final authorization = network._authorizationHeader();
        if (authorization != null) {
          options.headers["Authorization"] = authorization;
        }
      }
    }
    options.headers.remove(NhentaiNetwork._authRefreshHeader);
    handler.next(options);
  }

  @override
  void onError(DioException err, ErrorInterceptorHandler handler) {
    if (!_shouldRefresh(err)) {
      handler.next(err);
      return;
    }
    unawaited(_refreshAndRetry(err, handler));
  }

  Future<void> _refreshAndRetry(
      DioException err, ErrorInterceptorHandler handler) async {
    _NhentaiAuthState? refreshedState;
    try {
      refreshedState = await _refreshAuthTokensOnce(
          err.requestOptions.extra[NhentaiNetwork._authStateExtra]);
    } catch (_) {
      handler.next(err);
      return;
    }
    if (refreshedState == null || refreshedState != network._authState) {
      handler.next(err);
      return;
    }
    try {
      final options = err.requestOptions;
      options.extra[NhentaiNetwork._authRetriedExtra] = true;
      options.extra[NhentaiNetwork._authStateExtra] = refreshedState;
      options.headers.remove("Authorization");
      final response = await network.dio.fetch(options);
      handler.resolve(response);
    } catch (_) {
      handler.next(err);
    }
  }

  Future<_NhentaiAuthState?> _refreshAuthTokensOnce(_NhentaiAuthState state) {
    if (network._wasRefreshed(state)) {
      return Future.value(network._authState);
    }
    final current = _refreshing;
    if (current != null && _refreshingState == state) {
      return current;
    }
    final future = network._refreshAuthTokens(state);
    _refreshingState = state;
    _refreshing = future;
    future.then((_) {
      if (identical(_refreshing, future)) {
        _refreshing = null;
      }
    }, onError: (Object _, StackTrace __) {
      if (identical(_refreshing, future)) {
        _refreshing = null;
      }
    });
    return future;
  }

  bool _shouldRefresh(DioException err) {
    final response = err.response;
    if (response == null) {
      return false;
    }
    final options = response.requestOptions;
    if (!_isApiV2(options.uri) ||
        _isRefresh(options) ||
        options.uri.path == "/api/v2/auth/login" ||
        (options.extra[NhentaiNetwork._authStateExtra] != network._authState &&
            !network._wasRefreshed(
                options.extra[NhentaiNetwork._authStateExtra])) ||
        options.extra[NhentaiNetwork._authRetriedExtra] == true) {
      return false;
    }
    final code = response.statusCode;
    if (code == HttpStatus.unauthorized) {
      return true;
    }
    if (code != HttpStatus.forbidden) {
      return false;
    }
    final path = options.uri.path;
    return path.startsWith("/api/v2/user") ||
        path.startsWith("/api/v2/favorites") ||
        path.startsWith("/api/v2/blacklist") ||
        path.startsWith("/api/v2/auth/") ||
        RegExp(r"^/api/v2/galleries/[^/]+/favorite$").hasMatch(path);
  }
}
