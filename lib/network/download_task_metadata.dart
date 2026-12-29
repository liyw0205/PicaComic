import 'package:pica_comic/network/download_model.dart';
import 'package:pica_comic/network/source_error_message.dart';

/// Read-only lifecycle state for download task presentation.
enum DownloadTaskState { queued, running, paused, completed, failed, cancelled }

/// How the task authenticates with its source (display/capability hint only).
enum DownloadAuthKind { none, cookies, browserSession, cookieOrBrowser }

/// Coarse failure category derived from the existing credential-free reason.
enum DownloadErrorCategory {
  none,
  challenge,
  loginExpired,
  rateLimited,
  timeout,
  network,
  parse,
  cancelled,
  other
}

/// Read-only capability description for a download task.
class DownloadTaskCapabilities {
  const DownloadTaskCapabilities({
    required this.sourceKey,
    required this.displayLabel,
    required this.authKind,
    required this.resumable,
    required this.countsBytes,
    required this.streaming,
  });

  final String sourceKey;
  final String displayLabel;
  final DownloadAuthKind authKind;
  final bool resumable;
  final bool countsBytes;
  final bool streaming;
}

/// Stable source labels for download task presentation.
String downloadSourceLabel(DownloadType type) => switch (type) {
      DownloadType.picacg => '哔咔漫画',
      DownloadType.ehentai => 'E-Hentai',
      DownloadType.jm => '禁漫天堂',
      DownloadType.hitomi => 'Hitomi',
      DownloadType.htmanga => 'HtManga',
      DownloadType.nhentai => 'Nhentai',
      DownloadType.other => '下载',
      DownloadType.favorite => '收藏',
      DownloadType.rule34video => 'Rule34',
      DownloadType.missav => 'MissAV',
      DownloadType.hanime => 'Hanime',
      DownloadType.iwara => 'Iwara',
      DownloadType.jable => 'Jable',
    };

/// Capability metadata per source; never changes transport or execution.
DownloadTaskCapabilities downloadTaskCapabilities(DownloadType type) =>
    switch (type) {
      DownloadType.missav => const DownloadTaskCapabilities(
          sourceKey: 'missav',
          displayLabel: 'MissAV',
          authKind: DownloadAuthKind.cookieOrBrowser,
          resumable: true,
          countsBytes: true,
          streaming: true),
      DownloadType.rule34video => const DownloadTaskCapabilities(
          sourceKey: 'rule34video',
          displayLabel: 'Rule34',
          authKind: DownloadAuthKind.cookies,
          resumable: true,
          countsBytes: true,
          streaming: true),
      DownloadType.hanime => const DownloadTaskCapabilities(
          sourceKey: 'hanime',
          displayLabel: 'Hanime',
          authKind: DownloadAuthKind.cookies,
          resumable: true,
          countsBytes: true,
          streaming: true),
      DownloadType.iwara => const DownloadTaskCapabilities(
          sourceKey: 'iwara',
          displayLabel: 'Iwara',
          authKind: DownloadAuthKind.cookieOrBrowser,
          resumable: true,
          countsBytes: true,
          streaming: true),
      DownloadType.jable => const DownloadTaskCapabilities(
          sourceKey: 'jable',
          displayLabel: 'Jable',
          authKind: DownloadAuthKind.cookies,
          resumable: true,
          countsBytes: true,
          streaming: true),
      _ => DownloadTaskCapabilities(
          sourceKey: type.name,
          displayLabel: downloadSourceLabel(type),
          authKind: DownloadAuthKind.cookies,
          resumable: true,
          countsBytes: false,
          streaming: false),
    };

DownloadErrorCategory classifyDownloadError(String? reason) {
  if (reason == null || reason.isEmpty) return DownloadErrorCategory.none;
  if (reason.contains('Cancelled') || reason.contains('已取消')) {
    return DownloadErrorCategory.cancelled;
  }
  final presentation = describeSourceFailure(reason);
  return switch (presentation.action) {
    SourceFailureAction.verify => DownloadErrorCategory.challenge,
    SourceFailureAction.login => DownloadErrorCategory.loginExpired,
    SourceFailureAction.wait => DownloadErrorCategory.rateLimited,
    SourceFailureAction.offline => DownloadErrorCategory.network,
    SourceFailureAction.none => DownloadErrorCategory.cancelled,
    SourceFailureAction.retry => reason.contains('超时') ||
            reason.contains('Timeout')
        ? DownloadErrorCategory.timeout
        : reason.contains('解析') || reason.contains('FormatException')
            ? DownloadErrorCategory.parse
            : reason.contains('网络') || reason.contains('Socket')
                ? DownloadErrorCategory.network
                : DownloadErrorCategory.other,
    SourceFailureAction.report => DownloadErrorCategory.other,
  };
}

/// Common read-only task metadata mixed into [DownloadingItem] and
/// [DownloadedItem]. Does not alter storage, execution or resume semantics.
extension DownloadTaskMetadata on DownloadedItem {
  DownloadType get taskType => type;
  String? get failureReason => null;
  bool get countsBytes => false;
  int get downloadedPages => 0;
  int get totalPages => 0;

  DownloadTaskCapabilities get capabilities =>
      downloadTaskCapabilities(taskType);
  String get sourceKey => capabilities.sourceKey;
  String get sourceLabel => capabilities.displayLabel;
  DownloadErrorCategory get errorCategory =>
      classifyDownloadError(failureReason);
  bool get hasFailure => failureReason != null && failureReason!.isNotEmpty;
}

extension DownloadingTaskMetadata on DownloadingItem {
  DownloadTaskCapabilities get capabilities =>
      downloadTaskCapabilities(type);
  String get sourceKey => capabilities.sourceKey;
  String get sourceLabel => capabilities.displayLabel;
  DownloadErrorCategory get errorCategory =>
      classifyDownloadError(failureReason);
  bool get hasFailure => failureReason != null && failureReason!.isNotEmpty;
}

/// Read-only progress snapshot for uniform task views.
class DownloadTaskProgress {
  const DownloadTaskProgress({
    required this.state,
    required this.completed,
    required this.total,
    required this.countsBytes,
    required this.failureReason,
    required this.errorCategory,
  });

  final DownloadTaskState state;
  final int completed;
  final int total;
  final bool countsBytes;
  final String? failureReason;
  final DownloadErrorCategory errorCategory;

  double? get ratio => total > 0 ? (completed / total).clamp(0.0, 1.0) : null;
}

/// Human-readable status labels for a uniform task view.
String downloadTaskStateLabel(DownloadTaskState state) => switch (state) {
      DownloadTaskState.queued => '排队中',
      DownloadTaskState.running => '下载中',
      DownloadTaskState.paused => '已暂停',
      DownloadTaskState.completed => '已完成',
      DownloadTaskState.failed => '下载失败',
      DownloadTaskState.cancelled => '已取消',
    };

String downloadErrorCategoryLabel(DownloadErrorCategory category) =>
    switch (category) {
      DownloadErrorCategory.none => '',
      DownloadErrorCategory.challenge => '需验证',
      DownloadErrorCategory.loginExpired => '登录失效',
      DownloadErrorCategory.rateLimited => '请求受限',
      DownloadErrorCategory.timeout => '超时',
      DownloadErrorCategory.network => '网络异常',
      DownloadErrorCategory.parse => '解析失败',
      DownloadErrorCategory.cancelled => '已取消',
      DownloadErrorCategory.other => '其他错误',
    };

/// Read-only presentation summary shared by all download task types.
class DownloadTaskSummary {
  const DownloadTaskSummary({
    required this.sourceLabel,
    required this.sourceKey,
    required this.capabilities,
    required this.progress,
  });

  final String sourceLabel;
  final String sourceKey;
  final DownloadTaskCapabilities capabilities;
  final DownloadTaskProgress progress;

  String get stateLabel => downloadTaskStateLabel(progress.state);
  String get errorLabel => downloadErrorCategoryLabel(progress.errorCategory);
}

DownloadTaskSummary summarizeDownloadTask(DownloadedItem task,
        DownloadTaskProgress progress) =>
    DownloadTaskSummary(
      sourceLabel: task.sourceLabel,
      sourceKey: task.sourceKey,
      capabilities: task.capabilities,
      progress: progress,
    );
