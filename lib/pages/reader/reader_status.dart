import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class ReaderBatteryStatus {
  const ReaderBatteryStatus(this.level, this.charging);

  final int level;
  final bool charging;
  static const _channel = MethodChannel('pica_comic/reader_status');

  static Future<ReaderBatteryStatus?> read() async {
    if (defaultTargetPlatform != TargetPlatform.android) return null;
    try {
      final raw = await _channel.invokeMethod<Object?>('battery');
      if (raw is! Map) return null;
      final level = raw['level'];
      final charging = raw['charging'];
      if (level is! int || level < 0 || level > 100 || charging is! bool) {
        return null;
      }
      return ReaderBatteryStatus(level, charging);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }
}

class ReaderStatusInfo extends StatefulWidget {
  const ReaderStatusInfo({super.key, this.now = DateTime.now});

  final DateTime Function() now;

  @override
  State<ReaderStatusInfo> createState() => _ReaderStatusInfoState();
}

class _ReaderStatusInfoState extends State<ReaderStatusInfo>
    with WidgetsBindingObserver {
  Timer? _timer;
  late DateTime _time;
  ReaderBatteryStatus? _battery;
  bool _active = false;
  bool _sampling = false;
  bool _sampleAgain = false;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _time = widget.now();
    final state = WidgetsBinding.instance.lifecycleState;
    _active = state == null || state == AppLifecycleState.resumed;
    if (_active) _refresh();
  }

  void _refresh() {
    _time = widget.now();
    final milliseconds = 60000 - _time.second * 1000 - _time.millisecond;
    _timer = Timer(Duration(milliseconds: milliseconds), () {
      if (!mounted || !_active) return;
      setState(_refresh);
    });
    unawaited(_sample());
  }

  Future<void> _sample() async {
    if (_sampling) {
      _sampleAgain = true;
      return;
    }
    _sampling = true;
    final generation = _generation;
    try {
      final battery = await ReaderBatteryStatus.read();
      if (mounted && _active && generation == _generation) {
        setState(() => _battery = battery);
      }
    } finally {
      _sampling = false;
      if (mounted && _active && _sampleAgain) {
        _sampleAgain = false;
        unawaited(_sample());
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final active = state == AppLifecycleState.resumed;
    if (_active == active) return;
    _active = active;
    _generation++;
    _timer?.cancel();
    _sampleAgain = false;
    if (_active) setState(_refresh);
  }

  @override
  void dispose() {
    _active = false;
    _generation++;
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final time = '${_time.hour.toString().padLeft(2, '0')}:'
        '${_time.minute.toString().padLeft(2, '0')}';
    return IgnorePointer(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
        decoration: BoxDecoration(
            color: Colors.black.withOpacity(0.65),
            borderRadius: BorderRadius.circular(4)),
        child: DefaultTextStyle(
          style: const TextStyle(color: Colors.white, fontSize: 13),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            SizedBox(
                width: 37 * MediaQuery.textScalerOf(context).scale(1),
                child: Text(time)),
            if (_battery case final battery?) ...[
              const SizedBox(width: 8),
              Icon(
                  battery.charging
                      ? Icons.battery_charging_full
                      : battery.level <= 15
                          ? Icons.battery_alert
                          : Icons.battery_std,
                  size: 16,
                  color: battery.level <= 15 && !battery.charging
                      ? Colors.redAccent
                      : Colors.white),
              SizedBox(
                  width: 39 * MediaQuery.textScalerOf(context).scale(1),
                  child: Text('${battery.level}%', textAlign: TextAlign.end)),
            ],
          ]),
        ),
      ),
    );
  }
}
