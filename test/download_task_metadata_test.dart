import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/network/download_model.dart';
import 'package:pica_comic/network/download_task_metadata.dart';

class _FixtureTask implements DownloadedItem {
  _FixtureTask(this._type, this.id,
      {this.failureReason, bool countsBytes = false,
      int downloadedPages = 0, int totalPages = 0})
      : _countsBytes = countsBytes,
        _downloadedPages = downloadedPages,
        _totalPages = totalPages;

  final DownloadType _type;

  @override
  DownloadType get type => _type;
  @override
  String? directory;
  @override
  DateTime? time;
  @override
  final String id;
  @override
  final String? failureReason;
  @override
  bool get countsBytes => _countsBytes;
  final bool _countsBytes;
  @override
  int get downloadedPages => _downloadedPages;
  final int _downloadedPages;
  @override
  int get totalPages => _totalPages;
  final int _totalPages;

  @override
  String get name => 'fixture';
  @override
  List<String> get eps => const [];
  @override
  List<int> get downloadedEps => const [0];
  @override
  String get subTitle => '';
  @override
  List<String> get tags => const [];
  @override
  double? get comicSize => null;
  @override
  set comicSize(double? value) {}
  @override
  Map<String, dynamic> toJson() => {};
}

void main() {
  test('video sources expose stable keys, labels and capabilities', () {
    for (final entry in {
      DownloadType.missav: 'missav',
      DownloadType.rule34video: 'rule34video',
      DownloadType.hanime: 'hanime',
      DownloadType.iwara: 'iwara',
      DownloadType.jable: 'jable',
    }.entries) {
      final task = _FixtureTask(entry.key, 'task-${entry.key}');
      expect(task.sourceKey, entry.value);
      expect(task.sourceLabel, isNotEmpty);
      expect(task.capabilities.resumable, isTrue);
      expect(task.capabilities.countsBytes, isTrue);
      expect(task.capabilities.streaming, isTrue);
      expect(task.capabilities.authKind, isNot(DownloadAuthKind.none));
    }
  });

  test('error categories map credential-free reasons', () {
    expect(classifyDownloadError(null), DownloadErrorCategory.none);
    expect(classifyDownloadError('CloudflareException: https://missav.ai'),
        DownloadErrorCategory.challenge);
    expect(classifyDownloadError('Login expired'),
        DownloadErrorCategory.loginExpired);
    expect(classifyDownloadError('429 请求过于频繁'),
        DownloadErrorCategory.rateLimited);
    expect(classifyDownloadError('请求超时'), DownloadErrorCategory.timeout);
    expect(classifyDownloadError('Hanime 页面解析失败'),
        DownloadErrorCategory.parse);
    expect(classifyDownloadError('Cancelled'),
        DownloadErrorCategory.cancelled);
    expect(classifyDownloadError('SocketException: offline'),
        DownloadErrorCategory.network);
  });

  test('progress snapshot and summary expose bounded status', () {
    const progress = DownloadTaskProgress(
      state: DownloadTaskState.running,
      completed: 25,
      total: 100,
      countsBytes: true,
      failureReason: null,
      errorCategory: DownloadErrorCategory.none,
    );
    expect(progress.ratio, 0.25);
    final task = _FixtureTask(DownloadType.missav, 'missav-42');
    final summary = summarizeDownloadTask(task, progress);
    expect(summary.sourceLabel, 'MissAV');
    expect(summary.stateLabel, '下载中');
    expect(summary.errorLabel, '');
    expect(summary.capabilities.authKind, DownloadAuthKind.cookieOrBrowser);

    const failed = DownloadTaskProgress(
      state: DownloadTaskState.failed,
      completed: 0,
      total: 0,
      countsBytes: false,
      failureReason: 'CloudflareException: https://jable.tv/',
      errorCategory: DownloadErrorCategory.challenge,
    );
    expect(failed.ratio, isNull);
    expect(summarizeDownloadTask(task, failed).errorLabel, '需验证');
    expect(downloadTaskStateLabel(DownloadTaskState.paused), '已暂停');
  });
}
