import 'dart:io';

import 'package:flutter/services.dart';

import '../foundation/download_foreground.dart';

class DownloadForegroundPlatform implements DownloadForegroundPort {
  DownloadForegroundPlatform({
    MethodChannel channel =
        const MethodChannel('pica_comic/download_foreground'),
    bool? supported,
    this.timeout = const Duration(seconds: 5),
  })  : _channel = channel,
        supported = supported ?? Platform.isAndroid {
    if (timeout <= Duration.zero) throw ArgumentError.value(timeout, 'timeout');
  }

  final MethodChannel _channel;
  @override
  final bool supported;
  final Duration timeout;
  bool _listening = false;

  @override
  Future<String?> open() async {
    if (!supported) return null;
    final value = await _invoke('open');
    if (value == null) return null;
    if (value is! String) {
      throw const FormatException('Invalid download foreground session');
    }
    return DownloadForegroundStamp(session: value, revision: 1, run: 0).session;
  }

  Future<dynamic> _invoke(String method, [Map<String, dynamic>? arguments]) =>
      _channel.invokeMethod<dynamic>(method, arguments).timeout(timeout);

  Future<bool> _control(String method, DownloadForegroundStamp stamp,
      [DownloadForegroundProgress? progress]) async {
    if (!supported) return false;
    if (method != 'stop' && stamp.run == 0) {
      throw const FormatException('Missing download foreground run');
    }
    final value = await _invoke(method, {
      ...stamp.toMap(),
      if (progress != null) 'progress': progress.toMap(),
    });
    if (value is! bool) {
      throw const FormatException('Invalid download foreground response');
    }
    return value;
  }

  @override
  Future<bool> start(
          DownloadForegroundStamp stamp, DownloadForegroundProgress progress) =>
      _control('start', stamp, progress);

  @override
  Future<bool> update(
          DownloadForegroundStamp stamp, DownloadForegroundProgress progress) =>
      _control('update', stamp, progress);

  @override
  Future<bool> stop(DownloadForegroundStamp stamp) => _control('stop', stamp);

  @override
  void listenForEvents(void Function(DownloadForegroundEvent) onEvent) {
    if (!supported) return;
    _listening = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method != 'event') throw MissingPluginException();
      if (call.arguments is! Map) {
        throw const FormatException('Invalid download foreground event');
      }
      onEvent(DownloadForegroundEvent.fromMap(call.arguments));
      return null;
    });
  }

  @override
  void stopListeningForEvents() {
    if (!_listening) return;
    _listening = false;
    _channel.setMethodCallHandler(null);
  }
}

class DownloadForegroundLaunchPlatform {
  DownloadForegroundLaunchPlatform({
    MethodChannel channel =
        const MethodChannel('pica_comic/download_foreground_launch'),
    bool? supported,
    this.timeout = const Duration(seconds: 5),
  })  : _channel = channel,
        supported = supported ?? Platform.isAndroid {
    if (timeout <= Duration.zero) throw ArgumentError.value(timeout, 'timeout');
  }

  final MethodChannel _channel;
  final bool supported;
  final Duration timeout;
  bool _listening = false;

  Future<bool> take() async {
    if (!supported) return false;
    final value = await _channel.invokeMethod<dynamic>('take').timeout(timeout);
    if (value is! bool) {
      throw const FormatException('Invalid download notification click');
    }
    return value;
  }

  void listen(void Function() onAvailable) {
    if (!supported) return;
    _listening = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method != 'available') throw MissingPluginException();
      if (call.arguments != null) {
        throw const FormatException('Invalid download notification signal');
      }
      onAvailable();
      return null;
    });
  }

  void stopListening() {
    if (!_listening) return;
    _listening = false;
    _channel.setMethodCallHandler(null);
  }
}
