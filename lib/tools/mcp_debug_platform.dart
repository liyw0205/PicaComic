import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Android integration for the local MCP debug server.
///
/// The Dart side owns the HTTP server; Android only shows the ongoing
/// notification with the current address and a copy action.
class McpDebugPlatform {
  McpDebugPlatform._();

  static const _channel = MethodChannel('pica_comic/mcp_debug');

  /// Called once on startup to register the native notification listener so
  /// the notification's close action can stop the Dart server.
  static Future<void> init({Future<void> Function()? onStop}) async {
    try {
      _channel.setMethodCallHandler((call) async {
        if (call.method == 'stop') {
          await onStop?.call();
        }
        return true;
      });
      await _channel.invokeMethod<void>('init');
    } on MissingPluginException {
      // Other platforms keep the server running without a native notification.
    } on PlatformException catch (error) {
      debugPrint('[McpDebug] Native init failed: ${error.code}');
    }
  }

  static Future<void> start(String address) async {
    try {
      await _channel.invokeMethod<void>('start', {
        'address': address,
      });
    } on MissingPluginException {
      // Other platforms keep the server running without a native notification.
    } on PlatformException catch (error) {
      debugPrint('[McpDebug] Notification start failed: ${error.code}');
    }
  }

  static Future<void> update(String address) async {
    try {
      await _channel.invokeMethod<void>('update', {
        'address': address,
      });
    } on MissingPluginException {
      // Not an Android host.
    } on PlatformException catch (error) {
      debugPrint('[McpDebug] Notification update failed: ${error.code}');
    }
  }

  static Future<void> stop() async {
    try {
      await _channel.invokeMethod<void>('stop');
    } on MissingPluginException {
      // Not an Android host.
    } on PlatformException catch (error) {
      debugPrint('[McpDebug] Notification stop failed: ${error.code}');
    }
  }
}
