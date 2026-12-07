import 'dart:convert';
import 'dart:io';

import 'package:pica_comic/foundation/download_foreground.dart';

const session = 'bb1fbbbd-3461-466c-b1af-696cc9024f64';

void main(List<String> args) {
  if (args.length != 2) throw ArgumentError('Expected mode and fixture path');
  if (args[0] == 'prepare') {
    final progress = DownloadForegroundProgress(
        completed: 10, total: 0, title: 'Preparing', content: 'Tasks');
    File(args[1]).writeAsStringSync(jsonEncode({
      ...DownloadForegroundStamp(session: session, revision: 1, run: 1).toMap(),
      'progress': progress.toMap(),
    }));
  } else if (args[0] == 'check') {
    final event = DownloadForegroundEvent.fromMap(
        jsonDecode(File(args[1]).readAsStringSync()) as Map);
    if (event.session != session ||
        event.run != 1 ||
        event.reason != DownloadForegroundEventReason.timeout) {
      throw const FormatException('Native event does not match Dart protocol');
    }
    stdout.writeln('Native event decoded by Dart protocol.');
  } else {
    throw ArgumentError('Unknown fixture mode');
  }
}
