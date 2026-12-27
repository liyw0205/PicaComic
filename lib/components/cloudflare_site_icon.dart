import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:pica_comic/network/site_icon_cache.dart';

final _bundledChecks = <String, Future<bool>>{};

Future<bool> _hasBundledIcon(String? sourceKey) {
  if (sourceKey == null || sourceKey.isEmpty) return Future.value(false);
  return _bundledChecks.putIfAbsent(sourceKey, () async {
    try {
      await rootBundle.load('images/source_icons/$sourceKey.png');
      return true;
    } catch (_) {
      return false;
    }
  });
}

/// Renders a source's bundled icon when present, otherwise a validated cached
/// site icon, falling back to the original shield icon while loading or on
/// failure.
class CloudflareSiteIcon extends StatelessWidget {
  const CloudflareSiteIcon({
    required this.sourceKey,
    required this.origin,
    this.size = 22,
    this.color,
    this.cache,
    super.key,
  });

  final String? sourceKey;
  final String origin;
  final double size;
  final Color? color;
  final SiteIconCache? cache;

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<bool>(
      future: _hasBundledIcon(sourceKey),
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return Icon(Icons.shield_outlined, size: size, color: color);
        }
        if (snapshot.data == true) {
          return Image.asset(
            'images/source_icons/$sourceKey.png',
            width: size,
            height: size,
            fit: BoxFit.contain,
            errorBuilder: (_, __, ___) => _RemoteSiteIcon(
                origin: origin,
                size: size,
                color: color,
                cache: cache ?? SiteIconCache.shared),
          );
        }
        return _RemoteSiteIcon(
            origin: origin,
            size: size,
            color: color,
            cache: cache ?? SiteIconCache.shared);
      },
    );
  }
}

class _RemoteSiteIcon extends StatefulWidget {
  const _RemoteSiteIcon(
      {required this.origin,
      required this.size,
      required this.color,
      required this.cache});

  final String origin;
  final double size;
  final Color? color;
  final SiteIconCache cache;

  @override
  State<_RemoteSiteIcon> createState() => _RemoteSiteIconState();
}

class _RemoteSiteIconState extends State<_RemoteSiteIcon> {
  late Future<Uint8List?> _future;

  @override
  void initState() {
    super.initState();
    _future = widget.cache.load(widget.origin);
  }

  @override
  void didUpdateWidget(covariant _RemoteSiteIcon oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.origin != widget.origin || oldWidget.cache != widget.cache) {
      _future = widget.cache.load(widget.origin);
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<Uint8List?>(
        future: _future,
        builder: (context, snapshot) {
          final bytes = snapshot.data;
          if (bytes != null && bytes.isNotEmpty) {
            return Image.memory(
              bytes,
              width: widget.size,
              height: widget.size,
              fit: BoxFit.contain,
              errorBuilder: (_, __, ___) => _shield(),
            );
          }
          return _shield();
        },
      );

  Widget _shield() =>
      Icon(Icons.shield_outlined, size: widget.size, color: widget.color);
}
