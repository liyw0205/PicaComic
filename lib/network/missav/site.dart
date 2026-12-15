/// Language prefixes belong to page routes, not the shared item APIs.
class MissAvSite {
  MissAvSite._();

  static const languages = {
    'cn': '简体中文',
    'en': 'English',
    'ja': '日本語',
    'ko': '한국어',
    'ms': 'Bahasa Melayu',
    'th': 'ไทย',
  };
  static const homePath = '/cn';
  static const favoritePath = '/cn/saved';
  static const sections = {
    'new': '最近更新',
    'release': '最新发布',
    'today-hot': '今日热门',
    'weekly-hot': '本周热门',
    'monthly-hot': '本月热门',
    'chinese-subtitle': '中文字幕',
    'english-subtitle': '英文字幕',
    'uncensored-leak': '无码流出',
  };
  static const relationNames = {
    'genres': '题材 / Genres',
    'makers': '制作商 / Makers',
    'actresses': '演员 / Actresses',
    'series': '系列 / Series',
    'labels': '厂牌 / Labels',
    'tags': '标签 / Tags',
  };

  static String localize(String value, String language) {
    final uri = Uri.parse(value);
    final parts = uri.pathSegments.where((p) => p.isNotEmpty).toList();
    final index =
        parts.isNotEmpty && RegExp(r'^dm\d+$').hasMatch(parts.first) ? 1 : 0;
    if (parts.length > index && parts[index] == 'api') return value;
    if (parts.length > index && languages.containsKey(parts[index])) {
      parts[index] = languages.containsKey(language) ? language : 'cn';
    } else {
      parts.insert(index, languages.containsKey(language) ? language : 'cn');
    }
    return uri.replace(pathSegments: ['', ...parts]).toString();
  }

  static String routeKey(String value) {
    final parts =
        Uri.parse(value).pathSegments.where((p) => p.isNotEmpty).toList();
    if (parts.isNotEmpty && RegExp(r'^dm\d+$').hasMatch(parts.first)) {
      parts.removeAt(0);
    }
    if (parts.isNotEmpty && languages.containsKey(parts.first)) {
      parts.removeAt(0);
    }
    return parts.join('/');
  }

  static String? languageOf(String value) {
    final parts =
        Uri.parse(value).pathSegments.where((p) => p.isNotEmpty).toList();
    final index =
        parts.isNotEmpty && RegExp(r'^dm\d+$').hasMatch(parts.first) ? 1 : 0;
    return parts.length > index && languages.containsKey(parts[index])
        ? parts[index]
        : null;
  }
}
