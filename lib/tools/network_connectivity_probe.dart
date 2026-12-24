class EndpointProbeResult {
  const EndpointProbeResult({
    required this.name,
    required this.status,
    required this.milliseconds,
    this.detail = '',
  });

  final String name;
  final String status; // 'ok', 'cloudflare', 'blocked', 'http_error', 'failed'
  final int milliseconds;
  final String detail;

  bool get isOk => status == 'ok';
}

typedef SimpleProbeFetch
    = Future<({int statusCode, String body, String? cfMitigated})> Function(
        Uri uri);

class NetworkConnectivityProbe {
  static const endpoints = <String, String>{
    'Picacg': 'https://picaapi.picacomic.com/',
    'E-Hentai': 'https://e-hentai.org/',
    'JMComic': 'https://jmcomicgo.org/',
    'Nhentai': 'https://nhentai.net/',
    'MissAV': 'https://missav.ai/cn',
    'Jable': 'https://jable.tv/',
    'Hanime': 'https://hanime1.me/',
    'Iwara': 'https://iwara.tv/',
    'Rule34Video': 'https://rule34video.com/',
  };

  static Future<List<EndpointProbeResult>> probeAll({
    required SimpleProbeFetch fetcher,
    Duration timeout = const Duration(seconds: 8),
  }) async {
    final futures = endpoints.entries.map((entry) async {
      final sw = Stopwatch()..start();
      try {
        final res = await fetcher(Uri.parse(entry.value)).timeout(timeout);
        sw.stop();
        final status = res.statusCode;
        final isChallenge = res.cfMitigated == 'challenge' ||
            (status == 403 &&
                (res.body.contains('cf-chl-') || res.body.contains('_cf_chl_opt') ||
                    res.body.contains('Just a moment')));
        if (isChallenge) {
          return EndpointProbeResult(
              name: entry.key,
              status: 'cloudflare',
              milliseconds: sw.elapsedMilliseconds,
              detail: '需要网页验证');
        }
        if (status >= 200 && status < 400) {
          return EndpointProbeResult(
              name: entry.key,
              status: 'ok',
              milliseconds: sw.elapsedMilliseconds);
        }
        if (status == 401 || status == 403 || status == 429) {
          return EndpointProbeResult(
              name: entry.key,
              status: 'blocked',
              milliseconds: sw.elapsedMilliseconds,
              detail: 'HTTP $status');
        }
        return EndpointProbeResult(
            name: entry.key,
            status: 'http_error',
            milliseconds: sw.elapsedMilliseconds,
            detail: 'HTTP $status');
      } catch (e) {
        sw.stop();
        return EndpointProbeResult(
            name: entry.key,
            status: 'failed',
            milliseconds: sw.elapsedMilliseconds,
            detail: '连接失败/超时');
      }
    });
    return Future.wait(futures);
  }
}
