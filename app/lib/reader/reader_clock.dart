import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

const _device = MethodChannel('dev.monterrey/device');

/// The battery level, 0 … 100, or null where it can't be read.
Future<int?> batteryLevel() async {
  try {
    final level = await _device.invokeMethod<int>('battery');
    return level == null || level < 0 ? null : level;
  } catch (_) {
    return null;
  }
}

/// The time, and the battery level where it can be read, for a reader that
/// hides the status bar (backlog-tablet TAB-8). Updated on the minute.
class ReaderClock extends StatefulWidget {
  const ReaderClock({
    super.key,
    required this.style,
    this.now = DateTime.now,
    this.battery = batteryLevel,
  });

  final TextStyle style;
  final DateTime Function() now;
  final Future<int?> Function() battery;

  @override
  State<ReaderClock> createState() => _ReaderClockState();
}

class _ReaderClockState extends State<ReaderClock> {
  Timer? _timer;
  int? _level;

  @override
  void initState() {
    super.initState();
    _tick();
  }

  void _tick() {
    unawaited(_readBattery());
    final now = widget.now();
    _timer = Timer(
      Duration(seconds: 60 - now.second, milliseconds: -now.millisecond),
      () {
        if (!mounted) return;
        setState(() {});
        _tick();
      },
    );
  }

  Future<void> _readBattery() async {
    final level = await widget.battery();
    if (mounted && level != _level) setState(() => _level = level);
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final time = MaterialLocalizations.of(context).formatTimeOfDay(
      TimeOfDay.fromDateTime(widget.now()),
      alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
    );
    final level = _level;
    return Text(
      level == null ? time : '$time · $level%',
      style: widget.style,
      semanticsLabel: level == null ? time : '$time, battery $level percent',
    );
  }
}
