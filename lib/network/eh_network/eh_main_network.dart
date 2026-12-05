import 'dart:collection';
import 'dart:convert';

import 'package:cookie_jar/cookie_jar.dart';
import 'package:csslib/parser.dart' as css_parser;
import 'package:csslib/visitor.dart' as css;
import 'package:dio/dio.dart';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart';
import 'package:pica_comic/comic_source/built_in/ehentai.dart';
import 'package:pica_comic/comic_source/comic_source.dart' show ComicSource;
import 'package:pica_comic/foundation/log.dart';
import 'package:pica_comic/network/app_dio.dart';
import 'package:pica_comic/network/network_logging.dart';
import 'package:pica_comic/network/cache_network.dart';
import 'package:pica_comic/network/cookie_jar.dart';
import 'package:pica_comic/network/eh_network/account_cookies.dart';
import 'package:pica_comic/network/eh_network/eh_models.dart';
import 'package:pica_comic/network/eh_network/get_gallery_id.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/tools/extensions.dart';
import 'package:pica_comic/tools/js.dart';
import 'package:pica_comic/tools/translations.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../base.dart';
import '../http_client.dart';
import '../search_language.dart';

class EhNetwork {
  factory EhNetwork() => cache == null ? (cache = EhNetwork.create()) : cache!;

  static EhNetwork? cache;

  static EhNetwork createEhNetwork() => EhNetwork();

  EhNetwork.create({CachedNetwork Function()? cachedNetworkFactory})
      : _cachedNetworkFactory = cachedNetworkFactory ?? CachedNetwork.new {
    getCookies(true);
    folderNames = List.from(ehentai.data["favoriteNames"] ?? []);
    if (folderNames.length != 10) {
      folderNames = List.generate(10, (index) => "Favorite $index");
    }
  }

  final CachedNetwork Function() _cachedNetworkFactory;

  late List<String> folderNames;

  ///e-hentai的url
  String get ehBaseUrl => appdata.settings[20] == "0"
      ? "https://e-hentai.org"
      : "https://exhentai.org";

  ///api url
  get ehApiUrl => appdata.settings[20] == "0"
      ? "https://api.e-hentai.org/api.php"
      : "https://exhentai.org/api.php";

  final cookieJar = SingleInstanceCookieJar.instance!;

  ///给图片加载使用的cookie
  String cookiesStr = "";

  // 用于账号详情页面显示
  String id = "";
  String hash = "";
  String igneous = "";

  EhAccountCookies createAccountCookieManager() {
    final data = appdata;
    final source = ComicSource.find('ehentai');
    final sourceData = ehentai.data;
    final account = sourceData['account'];
    return EhAccountCookies(
      cookieJar: cookieJar,
      site: () => Uri.parse(ehBaseUrl),
      isCurrent: () =>
          identical(source, ehentai) &&
          identical(source, ComicSource.find('ehentai')) &&
          identical(cookieJar, SingleInstanceCookieJar.instance) &&
          identical(data, appdata) &&
          identical(sourceData, ehentai.data) &&
          account != null &&
          sourceData['account'] == account,
      onCommitted: (snapshot) {
        id = snapshot.values['ipb_member_id']!;
        hash = snapshot.values['ipb_pass_hash']!;
        igneous = snapshot.values['igneous']!;
        cookiesStr = snapshot.header;
      },
    );
  }

  ///设置请求cookie
  Future<String> getCookies(bool setNW, [String? url]) async {
    url ??= ehBaseUrl;

    var shouldAdd = [
      if (setNW) Cookie("nw", "1") else Cookie("nw", "0"),
      if (appdata.settings[75] != "") Cookie("sp", appdata.settings[75]),
    ];

    var cookies = cookieJar.loadForRequest(Uri.parse(url));

    if (ehentai.isLogin &&
        cookies.every((element) => element.name != "ipb_member_id")) {
      // 迁移旧版本数据
      SharedPreferences prefs = await SharedPreferences.getInstance();
      id = prefs.getString("ehId") ?? "";
      hash = prefs.getString("ehPassHash") ?? "";
      igneous = prefs.getString("ehIgneous") ?? "";

      shouldAdd.add(Cookie("ipb_member_id", id));
      shouldAdd.add(Cookie("ipb_pass_hash", hash));
      if (igneous.isNotEmpty) {
        shouldAdd.add(Cookie("igneous", igneous));
      }
    }

    cookieJar.saveFromResponse(Uri.parse(url), shouldAdd);

    var res = "";
    for (var cookie in cookies) {
      res += "${cookie.name}=${cookie.value}; ";
      if (cookie.name == "ipb_member_id") {
        id = cookie.value;
      } else if (cookie.name == "ipb_pass_hash") {
        hash = cookie.value;
      } else if (cookie.name == "igneous") {
        igneous = cookie.value;
      }
    }
    if (res.length < 2) {
      return "";
    }
    cookiesStr = res.substring(0, res.length - 2);
    return cookiesStr;
  }

  ///从url获取数据, 在请求时设置了cookie
  Future<Res<String>> request(String url,
      {Map<String, String>? headers,
      CacheExpiredTime expiredTime = CacheExpiredTime.short,
      bool setNW = true,
      CancelToken? cancelToken}) async {
    _throwIfCancelled(cancelToken, url);
    await getCookies(setNW, url);
    _throwIfCancelled(cancelToken, url);
    var options = BaseOptions(
        connectTimeout: const Duration(seconds: 8),
        sendTimeout: const Duration(seconds: 8),
        receiveTimeout: const Duration(seconds: 8),
        followRedirects: true,
        headers: {
          "user-agent": webUA,
          ...?headers,
          "host": Uri.parse(url).host
        });
    var dio = CachedNetwork();
    try {
      var data = await dio.get(url, options,
          cookieJar: cookieJar,
          expiredTime: expiredTime,
          cancelToken: cancelToken);
      _throwIfCancelled(cancelToken, url);
      if (data.data.isEmpty) {
        throw Exception("Empty Data. "
            "No permission to access this page.\n"
            "Please check your account and cookie.");
      }

      if (data.url.contains("bounce_login.php")) {
        throw Exception("未登录或登录到期".tl);
      }

      await getCookies(true);
      if ((data.data).substring(0, 4) == "Your") {
        dio.delete(url);
        return const Res(null,
            errorMessage: "Your IP address has been temporarily banned");
      }
      return Res(data.data);
    } on DioException catch (e) {
      if (e.type == DioExceptionType.cancel ||
          (cancelToken?.isCancelled ?? false)) {
        rethrow;
      }
      String? message;
      if (e.type != DioExceptionType.unknown) {
        message = e.message ?? "未知".tl;
      } else {
        message = e.toString().split("\n").elementAtOrNull(1);
      }
      return Res(null, errorMessage: message ?? "Network Error");
    } catch (e) {
      String? message;
      if (e.toString() != "null") {
        message = e.toString();
      }
      if (message?.contains("Redirect loop") ?? false) {
        message =
            "Redirect loop: No permission to view this page. \nCheck your account and cookie.";
      }
      return Res(null, errorMessage: message ?? "Network Error");
    }
  }

  final apiDio = logDio(BaseOptions());

  ///eh APi请求
  Future<Res<String>> apiRequest(
    Map<String, dynamic> data, {
    Map<String, String>? headers,
    CancelToken? cancelToken,
  }) async {
    _throwIfCancelled(cancelToken, ehApiUrl);
    await getCookies(false, ehApiUrl);
    _throwIfCancelled(cancelToken, ehApiUrl);
    await setNetworkProxy();

    try {
      var res = await apiDio.post<String>(ehApiUrl,
          data: data,
          cancelToken: cancelToken,
          options: Options(headers: {
            "user-agent": webUA,
            ...?headers,
            "host": Uri.parse(ehBaseUrl).host,
            "Cookie": cookiesStr
          }));
      _throwIfCancelled(cancelToken, ehApiUrl);
      return Res(res.data);
    } on DioException catch (e) {
      if (e.type == DioExceptionType.cancel ||
          (cancelToken?.isCancelled ?? false)) {
        rethrow;
      }
      String? message;
      if (e.type != DioExceptionType.unknown) {
        message = e.message ?? "未知".tl;
      } else {
        message = e.toString().split("\n").elementAtOrNull(1);
      }
      return Res(null, errorMessage: message ?? "Network Error");
    } catch (e) {
      String? message;
      if (e.toString() != "null") {
        message = e.toString();
      }
      return Res(null, errorMessage: message ?? "Network Error");
    }
  }

  Future<Res<String>> post(
    String url,
    dynamic data, {
    Map<String, String>? headers,
    CancelToken? cancelToken,
  }) async {
    _throwIfCancelled(cancelToken, url);
    await getCookies(true, url);
    _throwIfCancelled(cancelToken, url);
    await setNetworkProxy(); //更新代理
    _throwIfCancelled(cancelToken, url);
    var options = BaseOptions(
        connectTimeout: const Duration(seconds: 8),
        sendTimeout: const Duration(seconds: 8),
        receiveTimeout: const Duration(seconds: 8),
        receiveDataWhenStatusError: true,
        validateStatus: (status) => status == 200 || status == 302,
        headers: {"user-agent": webUA, ...?headers});

    var dio = logDio(options);
    dio.interceptors.add(CookieManagerSql(cookieJar));
    try {
      var res =
          await dio.post<String>(url, data: data, cancelToken: cancelToken);
      _throwIfCancelled(cancelToken, url);
      return Res(res.data ?? "");
    } on DioException catch (e) {
      if (e.type == DioExceptionType.cancel ||
          (cancelToken?.isCancelled ?? false)) {
        rethrow;
      }
      String? message;
      if (e.type != DioExceptionType.unknown) {
        message = e.message ?? "未知".tl;
      } else {
        message = e.toString().split("\n").elementAtOrNull(1);
      }
      return Res(null, errorMessage: message ?? "Network Error");
    } catch (e, s) {
      LogManager.addLog(LogLevel.error, "Network", "${e.runtimeType}\n$s");
      String? message;
      if (e.toString() != "null") {
        message = e.toString();
      }
      return Res(null, errorMessage: message ?? "Network Error");
    }
  }

  ///获取用户名, 同时用于检测cookie是否有效
  Future<bool> getUserName() async {
    try {
      var res = await request("https://forums.e-hentai.org/",
          headers: {
            "referer": "https://forums.e-hentai.org/index.php?",
            "accept":
                "text/html,application/xhtml+xml,application/xml;q=0.9,image/avif,image/webp,image/apng,*/*;q=0.8,application/signed-exchange;v=b3;q=0.7",
            "accept-encoding": "gzip, deflate, br",
            "accept-language": "zh-CN,zh;q=0.9,en-US;q=0.8,en;q=0.7",
            "user-agent": appdata.implicitData[3],
          },
          expiredTime: CacheExpiredTime.no);
      if (res.error) {
        return false;
      }

      var html = parse(res.data);
      var name = html.querySelector("div#userlinks > p.home > b > a");
      ehentai.data['name'] = name?.text ?? '';
      return name != null;
    } catch (e, s) {
      LogManager.addLog(LogLevel.error, "Network", "${e.runtimeType}\n$s");
      return false;
    }
  }

  Future<bool> validateCookies() async {
    String url = "https://e-hentai.org/home.php";
    await getCookies(false, url);
    var options = BaseOptions(
        connectTimeout: const Duration(seconds: 8),
        sendTimeout: const Duration(seconds: 8),
        receiveTimeout: const Duration(seconds: 8),
        followRedirects: false,
        headers: {
          "user-agent": webUA,
        });
    var dio = _cachedNetworkFactory();
    try {
      var res = await dio.get(url, options,
          cookieJar: cookieJar, expiredTime: CacheExpiredTime.no);
      if (res.statusCode != 200) return false;
      final name = parse(res.data)
          .querySelector("div#userlinks > p.home > b > a")
          ?.text
          .trim();
      if (name == null || name.isEmpty) return false;
      ehentai.data['name'] = name;
      return true;
    } catch (e, s) {
      LogManager.addLog(LogLevel.error, "Network", "${e.runtimeType}\n$s");
      return false;
    }
  }

  ///解析星星的html元素的位置属性, 返回评分
  double getStarsFromPosition(String position) {
    if (position.trim().isEmpty) return 0.5;

    num? pixels(css.Expression term) {
      if (term is css.LengthTerm && term.unitToString() == 'px') {
        return term.value is num ? term.value as num : null;
      }
      return term is css.NumberTerm && term.value == 0 ? 0 : null;
    }

    var stars = 0.5;
    var important = false;
    try {
      final sheet = css_parser.parse('.rating {$position}', errors: []);
      final rule = sheet.topLevels.whereType<css.RuleSet>().firstOrNull;
      if (rule == null) return stars;
      for (final declaration
          in rule.declarationGroup.declarations.whereType<css.Declaration>()) {
        if (declaration.property.toLowerCase() != 'background-position' ||
            (important && !declaration.important)) {
          continue;
        }
        final value = declaration.expression;
        if (value is! css.Expressions || value.expressions.length != 2) {
          continue;
        }
        final x = pixels(value.expressions[0]);
        final y = pixels(value.expressions[1]);
        if (x == null || y == null) continue;
        stars = switch ((x, y)) {
          (0, -1) => 5,
          (0, -21) => 4.5,
          (-16, -1) => 4,
          (-16, -21) => 3.5,
          (-32, -1) => 3,
          (-32, -21) => 2.5,
          (-48, -1) => 2,
          (-48, -21) => 1.5,
          (-64, -1) => 1,
          _ => 0.5,
        };
        important = declaration.important;
      }
    } catch (_) {
      // Missing or malformed rating CSS must not discard an otherwise valid gallery.
      return 0.5;
    }
    return stars;
  }

  String _listingCover(dom.Element? image) {
    final src = image?.attributes['src'];
    return src != null && src.isNotEmpty && !src.startsWith('data:')
        ? src
        : image?.attributes['data-src'] ?? '';
  }

  List<String> _listingTags(dom.Element item) {
    final tags = <String>[];

    void add(String? value) {
      final tag = value?.trim() ?? '';
      if (tag.isNotEmpty && !tags.contains(tag)) tags.add(tag);
    }

    for (final node in item.querySelectorAll('div.gt, div.gtl')) {
      add(node.attributes['title'] ?? node.text);
    }
    if (tags.isEmpty) {
      // Compact pages have used both nested title nodes and direct tag nodes.
      // Restrict the fallback to namespaced titles so cover/link metadata is
      // not exposed as a gallery tag.
      for (final node in item.querySelectorAll('[title]')) {
        final title = node.attributes['title'];
        if (title?.contains(':') == true) add(title);
      }
    }
    return tags;
  }

  ///从e-hentai链接中获取当前页面的所有画廊
  Future<Res<Galleries>> getGalleries(String url,
      {bool leaderboard = false, bool favoritePage = false}) async {
    //从一个链接中获取所有画廊, 同时获得下一页的链接
    //leaderboard比正常的表格多了第一列
    int t = 0;
    if (leaderboard) {
      t++;
    }
    var res = await request(url, expiredTime: CacheExpiredTime.no);
    if (res.error) {
      return Res(null, errorMessage: res.errorMessage);
    }
    try {
      var document = parse(res.data);
      var galleries = <EhGalleryBrief>[];

      // compact mode
      for (var item
          in document.querySelectorAll("table.itg.gltc > tbody > tr")) {
        try {
          var type = item.children[0 + t].children[0].text;
          var time = item.children[1 + t].children[2].children[0].text;
          var stars = getStarsFromPosition(item
                  .children[1 + t].children[2].children
                  .elementAtOrNull(1)
                  ?.attributes["style"] ??
              "");
          final cover =
              _listingCover(item.children[1 + t].querySelector('img'));
          var title = item.children[2 + t].children[0].children[0].text;
          var link = item.children[2 + t].children[0].attributes["href"];
          String uploader = "";
          int? pages;
          try {
            uploader = item.children[3 + t].children[0].children[0].text;
            pages = int.parse(item.children[3 + t].children[1].text.nums);
          } catch (e) {
            //收藏夹页没有uploader
          }
          final tags = _listingTags(item);

          galleries.add(EhGalleryBrief(
              title, type, time, uploader, cover, stars, link!, tags,
              pages: pages));
        } catch (e) {
          //表格中存在空行或者被屏蔽
          continue;
        }
      }

      // Thumbnail mode
      for (var item in document.querySelectorAll("div.gl1t")) {
        try {
          final title = item.querySelector("a")?.text ?? "Unknown";
          final type =
              item.querySelector("div.gl5t > div > div.cs")?.text ?? "Unknown";
          final time = item
                  .querySelectorAll("div.gl5t > div > div")
                  .firstWhereOrNull(
                      (element) => DateTime.tryParse(element.text) != null)
                  ?.text ??
              "Unknown";
          final coverPath = _listingCover(item.querySelector('img'));
          final stars = getStarsFromPosition(item
                  .querySelector("div.gl5t > div > div.ir")
                  ?.attributes["style"] ??
              "");
          final link = item.querySelector("a")?.attributes["href"] ?? "";
          final pages = int.tryParse(item
                  .querySelectorAll("div.gl5t > div > div")
                  .firstWhereOrNull((element) => element.text.contains("pages"))
                  ?.text
                  .nums ??
              "");
          galleries.add(EhGalleryBrief(
              title, type, time, "", coverPath, stars, link, _listingTags(item),
              pages: pages));
        } catch (e) {
          //忽视
        }
      }

      // Extended mode
      for (var item
          in document.querySelectorAll("table.itg.glte > tbody > tr")) {
        try {
          final title =
              item.querySelector("td.gl2e > div > a > div > div.glink")?.text ??
                  "Unknown";
          final type =
              item.querySelector("td.gl2e > div > div.gl3e > div.cn")?.text ??
                  "Unknown";
          final time = item
                  .querySelectorAll("td.gl2e > div > div.gl3e > div")
                  .firstWhereOrNull(
                      (element) => DateTime.tryParse(element.text) != null)
                  ?.text ??
              "Unknown";
          final uploader =
              item.querySelector("td.gl2e > div > div.gl3e > div > a")?.text ??
                  "Unknown";
          final coverPath =
              _listingCover(item.querySelector('td.gl1e > div > a > img'));
          final stars = getStarsFromPosition(item
                  .querySelector("td.gl2e > div > div.gl3e > div.ir")
                  ?.attributes["style"] ??
              "");
          final link =
              item.querySelector("td.gl1e > div > a")?.attributes["href"] ?? "";
          final tags = _listingTags(item);
          final pages = int.tryParse(item
                  .querySelectorAll("td.gl2e > div > div.gl3e > div")
                  .firstWhereOrNull((element) => element.text.contains("pages"))
                  ?.text
                  .nums ??
              "");
          galleries.add(EhGalleryBrief(
              title, type, time, uploader, coverPath, stars, link, tags,
              pages: pages));
        } catch (e) {
          //忽视
        }
      }

      // minimal mode
      for (var item
          in document.querySelectorAll("table.itg.gltm > tbody > tr")) {
        try {
          final title =
              item.querySelector("td.gl3m > a > div.glink")?.text ?? "Unknown";
          final type =
              item.querySelector("td.gl1m > div.cs")?.text ?? "Unknown";
          final time = item
                  .querySelectorAll("td.gl2m > div")
                  .firstWhereOrNull(
                      (element) => DateTime.tryParse(element.text) != null)
                  ?.text ??
              "Unknown";
          final uploader =
              item.querySelector("td.gl5m > div > a")?.text ?? "Unknown";
          final coverPath =
              _listingCover(item.querySelector('td.gl2m > div > div > img'));
          final stars = getStarsFromPosition(
              item.querySelector("td.gl4m > div.ir")?.attributes["style"] ??
                  "");
          final link =
              item.querySelector("td.gl3m > a")?.attributes["href"] ?? "";
          galleries.add(EhGalleryBrief(title, type, time, uploader, coverPath,
              stars, link, _listingTags(item)));
        } catch (e) {
          //忽视
        }
      }

      var g = Galleries();
      var nextButton = document.getElementById("dnext");
      if (nextButton == null) {
        g.next = null;
      } else {
        g.next = nextButton.attributes["href"];
      }
      g.galleries = galleries;

      //获取收藏夹名称
      if (favoritePage && ehentai.isLogin) {
        var names = <String>[];
        try {
          var folderDivs = document.querySelectorAll("div.fp");
          for (var folderDiv in folderDivs) {
            var name = folderDiv.children.elementAtOrNull(2)?.text ??
                "Favorite ${names.length}";
            var length = folderDiv.children.elementAtOrNull(0)?.text;
            if (length != null) {
              length = " ($length)";
            }
            length ??= "";
            names.add("$name$length");
          }
          if (names.length != 10) {
            names = names.sublist(0, 10);
          }
          bool isSame = true;
          if (folderNames.length == names.length) {
            for (int i = 0; i < folderNames.length; i++) {
              if (folderNames[i] != names[i]) {
                isSame = false;
                break;
              }
            }
          } else {
            isSame = false;
          }
          if (!isSame) {
            folderNames = names;
            ehentai.data["favoriteNames"] = names;
            await ehentai.saveData();
          }
        } catch (e) {
          //忽视
        }
        return Res(g, subData: folderNames);
      }
      return Res(g);
    } catch (e, s) {
      LogManager.addLog(
          LogLevel.error, "Data Analysis", "${e.runtimeType}\n$s");
      return Res(null, errorMessage: e.toString());
    }
  }

  ///获取画廊的下一页
  Future<bool> getNextPageGalleries(Galleries galleries) async {
    if (galleries.next == null) return true;
    var next = await getGalleries(galleries.next!);
    if (next.error) return false;
    galleries.galleries.addAll(next.data.galleries);
    galleries.next = next.data.next;
    return true;
  }

  Comment _parseComment(dom.Element e) {
    var name = e
            .getElementsByClassName("c3")[0]
            .getElementsByTagName("a")
            .elementAtOrNull(0)
            ?.text ??
        "未知";
    var time = e
            .getElementsByClassName("c3")
            .elementAtOrNull(0)
            ?.text
            .split('Posted on')
            .elementAtOrNull(1)
            ?.split('by')
            .elementAtOrNull(0)
            ?.trim() ??
        'unknown';
    var content = e.getElementsByClassName("c6")[0].text;
    var score = int.parse(e.querySelector("div.c5 > span")?.text ?? '0');
    var id = e.previousElementSibling?.attributes['name']?.nums ?? "0";
    bool voteUp = e
            .querySelector("a#comment_vote_up_$id")
            ?.attributes['style']
            ?.isNotEmpty ==
        true;
    bool voteDown = e
            .querySelector("a#comment_vote_down_$id")
            ?.attributes['style']
            ?.isNotEmpty ==
        true;
    bool? vote;
    if (voteUp) {
      vote = true;
    } else if (voteDown) {
      vote = false;
    }
    return Comment(id, name, content, time, score, vote);
  }

  ///从漫画详情页链接中获取漫画详细信息
  Future<Res<Gallery>> getGalleryInfo(String link, [bool setNW = true]) async {
    try {
      var res =
          await request(link, expiredTime: CacheExpiredTime.no, setNW: setNW);
      if (res.error) {
        return Res(null, errorMessage: res.errorMessage);
      }
      if (res.data.contains("Content Warning") &&
          res.data.contains("Never Warn Me Again")) {
        return const Res(null, errorMessage: "Content Warning");
      }
      var document = parse(res.data);
      //tags
      var tags = <String, List<String>>{};
      var tagLists =
          document.querySelectorAll("div#taglist > table > tbody > tr");
      for (var tr in tagLists) {
        var list = <String>[];
        for (var div in tr.children[1].children) {
          list.add(div.children[0].attributes["onclick"]!
              .split(":")[1]
              .split("'")[0]);
        }
        tags[tr.children[0].text.substring(0, tr.children[0].text.length - 1)] =
            list;
      }
      String maxPage = "1";

      for (var element in document.querySelectorAll("td.gdt2")) {
        if (element.text.contains("pages")) {
          maxPage = element.text.nums;
        }
      }

      bool favorite = true;
      if (document.getElementById("favoritelink")?.text ==
          " Add to Favorites") {
        favorite = false;
      }
      var coverPath = document
          .querySelector("div#gleft > div#gd1 > div")!
          .attributes["style"]!;
      coverPath =
          RegExp(r"https?://([-a-zA-Z0-9.]+(/\S*)?\.(?:jpg|jpeg|gif|png|webp))")
              .firstMatch(coverPath)![0]!;
      //评论
      var comments = <Comment>[];
      for (var c in document.getElementsByClassName("c1")) {
        comments.add(_parseComment(c));
      }
      //上传者
      var uploader =
          document.getElementById("gdn")!.children.elementAtOrNull(0)?.text ??
              "未知";

      //星星
      var stars = getStarsFromPosition(
          document.getElementById("rating_image")?.attributes["style"] ?? "");

      //平均分数
      var rating = document.getElementById("rating_label")?.text;
      //类型
      var type = document.getElementsByClassName("cs")[0].text;
      //时间
      var time = document
          .querySelector("div#gdd > table > tbody > tr > td.gdt2")!
          .text;
      //身份认证数据
      var auth = getVariablesFromJsCode(res.data);
      var thumbnailUrls = <String>[];
      var title = document.querySelector("h1#gn")!.text;
      var subTitle = document.querySelector("h1#gj")?.text;
      if (subTitle != null && subTitle.removeAllBlank == "") {
        subTitle = null;
      }

      var pageSize = 20;
      var width = 200;
      var ext = "webp";

      // Small Thumbnails on Page 0 (if exist)
      var smallThumbnails =
          document.querySelectorAll("div#gdt.gt100 > a > div");
      if (smallThumbnails.isNotEmpty) {
        // Merged
        var div = smallThumbnails[0].children.isEmpty
            ? smallThumbnails[0]
            : smallThumbnails[0].children[0];
        var style = div.attributes["style"];
        width = 100;
        pageSize = ext == "webp" ? 40 : 20;
        var r = style!.split("background:transparent url(")[1];
        var totalPages = document
            .querySelectorAll("table.ptt > tbody > tr > td > a")
            .where((element) => element.text.isNum)
            .last
            .text;
        var url = r.split(")")[0];
        ext = url.substring(url.lastIndexOf('.') + 1);
        auth["thumbnailKey"] = "$url $totalPages";
      }

      // Large Thumbnails on Page 0 (if exist)
      var largeThumbnails =
          document.querySelectorAll("div#gdt.gt200 > a > div");
      if (largeThumbnails.isNotEmpty) {
        pageSize = 20;
        var div = largeThumbnails[0].children.isEmpty
            ? largeThumbnails[0]
            : largeThumbnails[0].children[0];
        var style = div.attributes["style"];
        width = 200;
        var r = style!.split("background:transparent url(")[1];
        if (r.contains("px")) {
          // Merged
          var totalPages = document
              .querySelectorAll("table.ptt > tbody > tr > td > a")
              .where((element) => element.text.isNum)
              .last
              .text;
          var url = r.split(")")[0];
          ext = url.substring(url.lastIndexOf('.') + 1);
          auth["thumbnailKey"] = "$url $totalPages";
        } else {
          // Stand-alone (legacy)
          var totalPages = document
              .querySelectorAll("table.ptt > tbody > tr > td > a")
              .where((element) => element.text.isNum)
              .last
              .text;
          auth["thumbnailKey"] = "large thumbnail: $totalPages";
          thumbnailUrls.addAll(largeThumbnails.map((div) {
            div = div.children.isEmpty ? div : div.children[0];
            return div.attributes["style"]!
                .split("background:transparent url(")[1]
                .split(")")[0];
          }));
        }
      }

      var archiveDownload = document
          .querySelectorAll('a')
          .firstWhereOrNull((element) => element.text == "Archive Download")
          ?.attributes["onclick"];
      if (archiveDownload != null) {
        archiveDownload = archiveDownload.split("'")[1];
        if (archiveDownload.isURL) {
          auth["archiveDownload"] = archiveDownload;
        }
      }
      return Res(Gallery(
          title,
          type,
          time,
          uploader,
          stars,
          rating,
          coverPath,
          tags,
          comments,
          auth,
          favorite,
          link,
          maxPage,
          pageSize,
          thumbnailUrls,
          ext,
          width,
          subTitle));
    } catch (e, s) {
      LogManager.addLog(
          LogLevel.error, "Data Analysis", "${e.runtimeType}\n$s");
      return Res(null, errorMessage: e.toString());
    }
  }

  Future<Res<List<Comment>>> getComments(String url) async {
    var res = await request("$url?hc=1", expiredTime: CacheExpiredTime.no);
    if (res.error) {
      return Res(null, errorMessage: res.errorMessage);
    }
    try {
      var document = parse(res.data);
      var resComments = <Comment>[];
      var comments = document.getElementsByClassName("c1");
      for (var c in comments) {
        resComments.add(_parseComment(c));
      }
      return Res(resComments);
    } catch (e, s) {
      LogManager.addLog(
          LogLevel.error, "Data Analysis", "${e.runtimeType}\n$s");
      return Res(null, errorMessage: e.toString());
    }
  }

  Set<String> loadingReaderLinks = {};

  Future<Res<String>> getReaderLink(String gLink, int page,
      {CancelToken? cancelToken}) async {
    if (page < 1) return const Res.error("Invalid reader page");
    var res = await _getReaderLinks(gLink, 1, cancelToken: cancelToken);
    if (res.error) return Res.fromErrorRes(res);
    if (res.data.isEmpty) return const Res.error("No reader links found");
    if (page <= res.data.length) {
      return Res(res.data[page - 1]);
    }
    var urlsOnePage = res.data.length;

    final shouldLoadPage = (page - 1) ~/ urlsOnePage + 1;
    final urlsRes = (await _getReaderLinks(gLink, shouldLoadPage,
        cancelToken: cancelToken));
    if (urlsRes.error) {
      return Res.fromErrorRes(urlsRes);
    }
    final index = (page - 1) % urlsOnePage;
    if (index >= urlsRes.data.length) {
      return const Res.error("Reader link not found");
    }
    return Res(urlsRes.data[index]);
  }

  List<String> _orderReaderLinks(String galleryLink, List<String> links) {
    final segments = Uri.tryParse(galleryLink)?.pathSegments;
    if (segments == null) return links;
    final galleryIndex = segments.indexOf('g');
    if (galleryIndex < 0 || galleryIndex + 1 >= segments.length) return links;
    final galleryId = segments[galleryIndex + 1];
    if (!RegExp(r'^\d+$').hasMatch(galleryId)) return links;

    final numberedLinks = <(int, String)>[];
    final seenPages = <int>{};
    for (final link in links) {
      final path = Uri.tryParse(link)?.pathSegments;
      final match = path == null || path.isEmpty
          ? null
          : RegExp(r'^(\d+)-(\d+)$').firstMatch(path.last);
      final page = match == null || match.group(1) != galleryId
          ? null
          : int.tryParse(match.group(2)!);
      if (page == null || page < 1 || !seenPages.add(page)) return links;
      numberedLinks.add((page, link));
    }
    numberedLinks.sort((a, b) => a.$1.compareTo(b.$1));
    return numberedLinks.map((entry) => entry.$2).toList();
  }

  /// page starts from 1
  Future<Res<List<String>>> _getReaderLinks(String link, int page,
      {CancelToken? cancelToken}) async {
    String url = link;
    if (page != 1) {
      url = url.contains("?") ? "$url&p=${page - 1}" : "$url?p=${page - 1}";
    }
    while (loadingReaderLinks.contains(url)) {
      _throwIfCancelled(cancelToken, url);
      await Future.delayed(const Duration(milliseconds: 200));
    }
    _throwIfCancelled(cancelToken, url);
    loadingReaderLinks.add(url);
    try {
      var res = await request(url, cancelToken: cancelToken);
      if (res.error) {
        return Res(null, errorMessage: res.errorMessage);
      }
      var urls_ = <String>[];
      var temp = parse(res.data);
      var links = temp.querySelectorAll("div#gdt > a");
      for (var link in links) {
        urls_.add(link.attributes["href"]!);
      }
      return Res(_orderReaderLinks(link, urls_));
    } catch (e, s) {
      if ((e is DioException && e.type == DioExceptionType.cancel) ||
          (cancelToken?.isCancelled ?? false)) {
        rethrow;
      }
      LogManager.addLog(
          LogLevel.error, "Data Analysis", "${e.runtimeType}\n$s");
      return Res(null, errorMessage: e.toString());
    } finally {
      loadingReaderLinks.remove(url);
    }
  }

  Future<(String image, String? nl)> getImageLinkWithNL(
      String gid, String imgKey, int p, String nl,
      {CancelToken? cancelToken}) async {
    var res = await request("$ehBaseUrl/s/$imgKey/$gid-$p?nl=$nl",
        cancelToken: cancelToken);
    if (res.error) {
      throw res.errorMessage ?? "error";
    } else {
      var document = parse(res.data);
      var image = document.querySelector("div#i3 > a > img")?.attributes["src"];
      var nl = document
          .querySelector("div#i6 > div > a#loadfail")
          ?.attributes["onclick"]
          ?.split('\'')
          .firstWhereOrNull((element) => element.contains('-'));
      return (image ?? (throw "Failed to get image."), nl);
    }
  }

  void _throwIfCancelled(CancelToken? cancelToken, String url) {
    if (cancelToken?.isCancelled ?? false) {
      throw DioException(
        requestOptions: RequestOptions(path: url),
        type: DioExceptionType.cancel,
      );
    }
  }

  // Deprecated due to page-wise decentralized thumbnail
  Future<Res<List<String>>> getThumbnailUrls(Gallery gallery) async {
    if (gallery.auth!["thumbnailKey"] == null) {
      var res = await request(gallery.link);
      if (res.error) {
        return Res.fromErrorRes(res);
      }
      var document = parse(res.data);
      var div = document.querySelectorAll("div#gdt > a > div")[0];
      div = div.children.isEmpty ? div : div.children[0];
      var style = div.attributes["style"];
      var url = style!.split("background:transparent url(")[1].split(")")[0];
      gallery.auth!["thumbnailKey"] = url;
    }
    return Res(List.generate(int.parse(gallery.maxPage), (index) {
      var page = (index ~/ gallery.pageSize).toString();
      if (page.length == 1) {
        page = "0$page";
      }
      return "${gallery.auth!["thumbnailKey"]!}/${getGalleryId(gallery.link)}-$page.${gallery.ext}";
    }));
  }

  Future<Res<List<String>>> getThumbnails(Gallery gallery, int page) async {
    var res = await request("${gallery.link}?p=${page - 1}");
    if (res.error) {
      return Res.fromErrorRes(res);
    }
    var document = parse(res.data);
    return Res(document.querySelectorAll("div#gdt > a > div").map((div) {
      div = div.children.isEmpty ? div : div.children[0];
      var style = div.attributes["style"];
      var url = style!.split("background:transparent url(")[1].split(")")[0];
      return url;
    }).toList());
  }

  List<String> _splitKeyword(String keyword) {
    var res = <String>[];
    var buffer = StringBuffer();
    var qs = Queue<String>();
    for (int i = 0; i < keyword.length; i++) {
      var char = keyword[i];
      if (char == '"' || char == "'") {
        if (qs.isEmpty) {
          qs.add(char);
        } else {
          if (qs.first == char) {
            qs.removeFirst();
          } else {
            qs.add(char);
          }
        }
      }
      if (char == ' ') {
        if (qs.isEmpty) {
          res.add(buffer.toString());
          buffer.clear();
        } else {
          buffer.write(char);
        }
      } else {
        buffer.write(char);
      }
    }
    if (buffer.isNotEmpty) {
      res.add(buffer.toString());
    }
    return res;
  }

  ///搜索e-hentai
  Future<Res<Galleries>> search(String keyword,
      {int? fCats,
      int? startPages,
      int? endPages,
      int? minStars,
      int? expunged,
      int? languageIndex}) async {
    keyword = keyword.replaceAll(RegExp(r"\s+"), " ").trim();
    keyword = withDefaultSearchLanguage(
        keyword, languageIndex ?? int.tryParse(appdata.settings[69]) ?? 0);
    if (keyword.contains(" | ")) {
      var keywords = _splitKeyword(keyword);
      var newKeywords = <String>[];
      for (var k in keywords) {
        if (!k.contains(' | ')) {
          newKeywords.add(k);
        } else {
          var lr = k.split(':');
          if (lr.length != 2 &&
              !((lr[1].startsWith('"') && lr[1].endsWith('"')) ||
                  (lr[1].startsWith("'") && lr[1].endsWith("'")))) {
            newKeywords.add(k);
          } else {
            var key = lr[0];
            var value = lr[1].substring(1, lr[1].length - 1);
            value = '${value.split(' | ').first}\$';
            newKeywords.add('$key:"$value"');
          }
        }
      }
      keyword = newKeywords.join(' ');
    }
    var requestUrl = "$ehBaseUrl/?f_search=$keyword";
    if (fCats != null) {
      requestUrl += "&f_cats=$fCats";
    }
    if (startPages != null) {
      requestUrl += "&f_spf=$startPages";
    }
    if (endPages != null) {
      requestUrl += "&f_spt=$endPages";
    }
    if (minStars != null) {
      requestUrl += "&f_srdd=$minStars";
    }
    if (expunged != null && expunged == 1) {
      requestUrl += "&f_sh=on";
    }
    return getGalleries(requestUrl);
  }

  Future<Res<List<EhGalleryBrief>>> getLeaderBoardByPage(
      int type, int page) async {
    var res = await getGalleries(
      "https://e-hentai.org/toplist.php?tl=$type&p=$page",
      leaderboard: true,
    );
    if (res.error) {
      return Res.fromErrorRes(res);
    }
    return Res(res.data.galleries, subData: 200);
  }

  ///获取排行榜
  Future<Res<EhLeaderboard>> getLeaderboard(EhLeaderboardType type) async {
    var res = await getGalleries(
        "https://e-hentai.org/toplist.php?tl=${type.value}",
        leaderboard: true);
    if (res.error) return Res(null, errorMessage: res.errorMessage);
    return Res(EhLeaderboard(type, res.data.galleries, 0));
  }

  ///获取排行榜的下一页
  Future<void> getLeaderboardNextPage(EhLeaderboard leaderboard) async {
    if (leaderboard.loaded == EhLeaderboard.max) {
      return;
    } else {
      var res = await getGalleries(
          "https://e-hentai.org/toplist.php?tl=${leaderboard.type.value}&p=${leaderboard.loaded + 1}",
          leaderboard: true);
      if (!res.error) {
        leaderboard.galleries.addAll(res.data.galleries);
      }
      leaderboard.loaded++;
    }
  }

  ///评分
  Future<bool> rateGallery(Map<String, String> auth, int rating) async {
    var res = await apiRequest({
      "method": "rategallery",
      "apiuid": auth["apiuid"],
      "apikey": auth["apikey"],
      "gid": auth["gid"],
      "token": auth["token"],
      "rating": rating
    });
    return !res.error;
  }

  ///收藏
  Future<bool> favorite(String gid, String token, {String id = "0"}) async {
    var res = await post(
        "https://e-hentai.org/gallerypopups.php?gid=$gid&t=$token&act=addfav",
        "favcat=$id&favnote=&apply=Add+to+Favorites&update=1",
        headers: {"Content-Type": "application/x-www-form-urlencoded"});
    if (res.error) {
      return false;
    }
    if (res.error || res.data.isEmpty || res.data[0] != "<") {
      return false;
    } else {
      return true;
    }
  }

  ///取消收藏
  Future<bool> unfavorite(String gid, String token) async {
    var res = await post(
        "https://e-hentai.org/gallerypopups.php?gid=$gid&t=$token&act=addfav",
        "favcat=favdel&favnote=&apply=Apply+Changes&update=1",
        headers: {"Content-Type": "application/x-www-form-urlencoded"});
    if (res.error || res.data[0] != "<") {
      return false;
    } else {
      return true;
    }
  }

  Future<bool> unfavorite2(String gid) async {
    var res = await post("https://e-hentai.org/favorites.php",
        "ddact=delete&modifygids%5B%5D=$gid",
        headers: {"Content-Type": "application/x-www-form-urlencoded"});
    if (res.error) {
      return false;
    } else {
      return true;
    }
  }

  ///发送评论
  Future<Res<bool>> comment(String content, String link) async {
    var res = await post(
        link, "commenttext_new=${Uri.encodeComponent(content)}",
        headers: {"Content-Type": "application/x-www-form-urlencoded"});

    if (res.error) {
      return Res(null, errorMessage: res.errorMessage);
    }
    var document = parse(res.data);
    if (document.querySelector("p.br") != null) {
      return Res(null, errorMessage: document.querySelector("p.br")!.text);
    }
    return const Res(true);
  }

  Future<Res<EhImageLimit>> getImageLimit() async {
    if (!ehentai.isLogin) {
      return const Res(null, errorMessage: "Not logged in");
    }
    var [res, res1] = await Future.wait([
      request("https://e-hentai.org/home.php",
          expiredTime: CacheExpiredTime.no),
      request("https://e-hentai.org/exchange.php?t=gp",
          expiredTime: CacheExpiredTime.no)
    ]);
    if (res.error) {
      return Res.fromErrorRes(res);
    }
    if (res1.error) {
      return Res.fromErrorRes(res1);
    }
    var document = parse(res.data);
    var infoBox = document
        .querySelectorAll("div.homebox > p")
        .firstWhere((element) => element.text.contains("You are currently at"));
    var [current, limit] =
        infoBox.querySelectorAll("strong").map((e) => e.text).toList();
    var resetBox = document
        .querySelectorAll("div.homebox > p")
        .firstWhere((element) => element.text.contains("Reset Cost"));
    var cost = resetBox.querySelector("strong")!.text;
    document = parse(res1.data);
    var credits = document
        .querySelectorAll("div.outer > div > div")
        .where((element) =>
            element.children.isEmpty && element.text.contains("Credits"))
        .map((e) => e.text.nums)
        .first;
    var gp = document
        .querySelectorAll("div.outer > div > div")
        .where((element) =>
            element.children.isEmpty && element.text.contains("kGP"))
        .map((e) => e.text.nums)
        .first;
    return Res(EhImageLimit(int.parse(current.nums), int.parse(limit.nums),
        int.parse(cost.nums), int.parse(gp.nums), int.parse(credits.nums)));
  }

  Future<bool> resetImageLimit() async {
    if (!ehentai.isLogin) {
      return false;
    }
    var res = await post(
        "https://e-hentai.org/home.php", "reset_imagelimit=Reset+Limit",
        headers: {"Content-Type": "application/x-www-form-urlencoded"});
    if (res.error) {
      return false;
    }
    return true;
  }

  /// key - value: id - name
  Future<Res<Map<String, String>>> getProfiles() async {
    var res = await request("$ehBaseUrl/uconfig.php",
        expiredTime: CacheExpiredTime.no);
    if (res.error) {
      return Res.fromErrorRes(res);
    }
    var document = parse(res.data);
    var options =
        document.querySelectorAll("select[name=profile_set] > option");
    if (options.isEmpty) {
      return const Res.error("No profiles found");
    } else {
      return Res({for (var e in options) e.attributes["value"] ?? "": e.text});
    }
  }

  Future<Res<ArchiveDownloadInfo>> getArchiveDownloadInfo(String url) async {
    var res = await request(url, expiredTime: CacheExpiredTime.no);
    if (res.error) {
      return Res.fromErrorRes(res);
    }
    try {
      var document = parse(res.data);
      var body = document.querySelector("div#db")!;
      int index = url.contains("exhentai") ? 1 : 3;
      var origin = body.children[index].children[0];
      var originCost = origin.querySelector("div > strong")!.text;
      var originSize = origin.querySelector("p > strong")!.text;
      var resample = body.children[index].children[1];
      var resampleCost = resample.querySelector("div > strong")!.text;
      var resampleSize = resample.querySelector("p > strong")!.text;
      return Res(ArchiveDownloadInfo(
        originSize,
        resampleSize,
        originCost,
        resampleCost,
        document.querySelector("form#invalidate_form")?.attributes["action"],
      ));
    } catch (e, s) {
      LogManager.addLog(
          LogLevel.error,
          "Network",
          "${safeNetworkUrl(url)}\n${e.runtimeType}\n$s\n"
              "Response: ${networkPayloadSummary(res.data)}");
      return Res.error(e.toString());
    }
  }

  Future<Res<ArchiveDownloadInfo>> cancelAndReloadArchiveInfo(
      ArchiveDownloadInfo info) async {
    var url = info.cancelUnlockUrl!;
    var res = await post(url, "invalidate_sessions=1", headers: {
      "content-type": "application/x-www-form-urlencoded",
    });
    if (res.error) {
      return Res.fromErrorRes(res);
    }
    try {
      var document = parse(res.data);
      var body = document.querySelector("div#db")!;
      int index = url.contains("exhentai") ? 1 : 3;
      var origin = body.children[index].children[0];
      var originCost = origin.querySelector("div > strong")!.text;
      var originSize = origin.querySelector("p > strong")!.text;
      var resample = body.children[index].children[1];
      var resampleCost = resample.querySelector("div > strong")!.text;
      var resampleSize = resample.querySelector("p > strong")!.text;
      return Res(ArchiveDownloadInfo(
        originSize,
        resampleSize,
        originCost,
        resampleCost,
        document.querySelector("form#invalidate_form")?.attributes["action"],
      ));
    } catch (e, s) {
      LogManager.addLog(
          LogLevel.error,
          "Network",
          "${safeNetworkUrl(url)}\n${e.runtimeType}\n$s\n"
              "Response: ${networkPayloadSummary(res.data)}");
      return Res.error(e.toString());
    }
  }

  Future<Res<String>> getArchiveDownloadLink(String apiUrl, int type,
      {CancelToken? cancelToken}) async {
    try {
      var data = type == 1
          ? "dltype=org&dlcheck=Download+Original+Archive"
          : "dltype=res&dlcheck=Download+Resample+Archive";
      var res = await post(apiUrl, data,
          headers: {
            "content-type": "application/x-www-form-urlencoded",
          },
          cancelToken: cancelToken);
      if (res.error) {
        return Res.fromErrorRes(res);
      }
      var document = parse(res.data);
      var link = document.querySelector("a")?.attributes["href"];
      if (link == null) {
        return const Res.error("Failed to get download link");
      }
      _throwIfCancelled(cancelToken, link);
      var res2 = await logDio().get<String>(link, cancelToken: cancelToken);
      _throwIfCancelled(cancelToken, link);
      document = parse(res2.data);
      var link2 = document.querySelector("a")?.attributes["href"];
      var host = Uri.parse(link).host;
      return Res("https://$host$link2");
    } catch (e) {
      if ((e is DioException && e.type == DioExceptionType.cancel) ||
          (cancelToken?.isCancelled ?? false)) {
        rethrow;
      }
      return Res.error(e.toString());
    }
  }

  Future<Res<int>> voteComment(
      Map<String, String> auth, String cid, bool isUp) async {
    var res = await apiRequest({
      "method": "votecomment",
      "apikey": auth["apikey"],
      "apiuid": auth["apiuid"],
      "comment_id": cid,
      "gid": auth["gid"],
      "token": auth["token"],
      "comment_vote": isUp ? "1" : "-1"
    });
    if (res.error) {
      return Res.fromErrorRes(res);
    }
    try {
      var json = jsonDecode(res.data);
      var newScore = json["comment_score"];
      if (newScore is! int) {
        return const Res.error("Failed to get new score");
      }
      return Res(newScore);
    } catch (e) {
      return Res.error(e.toString());
    }
  }
}
