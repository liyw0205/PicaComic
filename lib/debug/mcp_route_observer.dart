import 'package:flutter/widgets.dart';

/// Tracks the root navigator stack so MCP status reports can describe where
/// the app currently is without coupling to individual pages.
class McpDebugRouteObserver extends NavigatorObserver {
  McpDebugRouteObserver._();

  static final instance = McpDebugRouteObserver._();

  final List<Route<dynamic>> _routes = [];

  List<String> get snapshot => [
        for (final route in _routes)
          route.settings.name ??
              (route.isFirst ? 'root' : route.runtimeType.toString()),
      ];

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _routes.add(route);
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _routes.remove(route);
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _routes.remove(route);
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    final index = oldRoute == null ? -1 : _routes.indexOf(oldRoute);
    if (newRoute == null) {
      if (index >= 0) _routes.removeAt(index);
      return;
    }
    if (index >= 0) {
      _routes[index] = newRoute;
    } else {
      _routes.add(newRoute);
    }
  }
}
