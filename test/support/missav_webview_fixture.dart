import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

class MissAvTestWebViewController extends PlatformInAppWebViewController {
  MissAvTestWebViewController()
      : super.implementation(
            const PlatformInAppWebViewControllerCreationParams(id: 1));
  Map<String, Object?> snapshot = {'pending': true};
  Object? Function(String)? javascriptResult;
  Object? Function(String, Map<String, dynamic>)? asyncJavascriptResult;
  WebUri? currentUrl;
  final evaluations = <String>[];
  final requests = <Map<String, dynamic>>[];
  final navigations = <String>[];
  int stops = 0;
  @override
  Future<dynamic> evaluateJavascript(
      {required String source, ContentWorld? contentWorld}) async {
    evaluations.add(source);
    return javascriptResult?.call(source) ?? jsonEncode(snapshot);
  }

  @override
  Future<WebUri?> getUrl() async => currentUrl;

  @override
  Future<CallAsyncJavaScriptResult?> callAsyncJavaScript(
      {required String functionBody,
      Map<String, dynamic> arguments = const {},
      ContentWorld? contentWorld}) async {
    requests.add(arguments);
    final value = asyncJavascriptResult?.call(functionBody, arguments) ??
        {
          'url': arguments['url'],
          'status': 200,
          'body': '<meta property="og:title" content="Browser detail">',
        };
    return CallAsyncJavaScriptResult(value: value);
  }

  @override
  Future<void> stopLoading() async {
    stops++;
  }

  @override
  Future<void> loadUrl(
      {required URLRequest urlRequest,
      Uri? iosAllowingReadAccessTo,
      WebUri? allowingReadAccessTo}) async {
    navigations.add(urlRequest.url.toString());
  }

  @override
  void dispose({bool isKeepAlive = false}) {}
}

class MissAvTestWebViewPlatform extends InAppWebViewPlatform {
  final controller = MissAvTestWebViewController();
  int creations = 0;
  @override
  PlatformInAppWebViewWidget createPlatformInAppWebViewWidget(
          PlatformInAppWebViewWidgetCreationParams params) =>
      _PlatformWidget(params, this);
}

class _PlatformWidget extends PlatformInAppWebViewWidget {
  _PlatformWidget(super.params, this.platform) : super.implementation();
  final MissAvTestWebViewPlatform platform;
  @override
  T controllerFromPlatform<T>(PlatformInAppWebViewController controller) =>
      InAppWebViewController.fromPlatform(platform: controller) as T;
  @override
  Widget build(BuildContext context) =>
      _View(params: params, platform: platform);
  @override
  void dispose() {}
}

class _View extends StatefulWidget {
  const _View({required this.params, required this.platform});
  final PlatformInAppWebViewWidgetCreationParams params;
  final MissAvTestWebViewPlatform platform;
  @override
  State<_View> createState() => _ViewState();
}

class _ViewState extends State<_View> {
  @override
  void initState() {
    super.initState();
    widget.platform.creations++;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        widget.params.onWebViewCreated?.call(
            widget.params.controllerFromPlatform!(widget.platform.controller));
      }
    });
  }

  @override
  Widget build(BuildContext context) =>
      const SizedBox(key: Key('fixture-browser'));
}
