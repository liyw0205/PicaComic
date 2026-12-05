import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as path;

class HistoryWidgetPlatform {
  HistoryWidgetPlatform({
    MethodChannel channel = const MethodChannel('pica_comic/history_widget'),
    bool? supported,
  })  : _channel = channel,
        supported = supported ?? Platform.isAndroid;

  final MethodChannel _channel;
  final bool supported;

  Future<Directory?> directory() async {
    if (!supported) return null;
    final value = await _channel.invokeMethod<dynamic>('directory');
    if (value is! String ||
        !path.posix.isAbsolute(value) ||
        path.posix.normalize(value) != value ||
        path.posix.basename(value) != 'history_widget' ||
        utf8.encode(value).length > 4096 ||
        value.runes.any((rune) => rune < 32)) {
      throw const FormatException('Invalid history widget directory');
    }
    return Directory(value);
  }

  Future<bool> refresh() async {
    if (!supported) return false;
    final value = await _channel.invokeMethod<dynamic>('refresh');
    if (value is! bool) {
      throw const FormatException('Invalid history widget refresh response');
    }
    return value;
  }
}
