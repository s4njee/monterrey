// Frame times from the app itself (backlog B16.2). A hidden switch, a long
// press on About in Settings, writes them to a file that can be shared.
import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:path_provider/path_provider.dart';

import 'device_power.dart';

/// Frame times gathered on one screen, in milliseconds.
class FrameTimes {
  final _build = <double>[];
  final _raster = <double>[];
  final _total = <double>[];

  int get frames => _total.length;

  void add(double build, double raster) {
    _build.add(build);
    _raster.add(raster);
    // They run side by side: a frame is late when either is.
    _total.add(max(build, raster));
  }

  static double at(List<double> times, double share) {
    if (times.isEmpty) return 0;
    final sorted = [...times]..sort();
    return sorted[((sorted.length * share).ceil() - 1).clamp(
      0,
      sorted.length - 1,
    )];
  }

  /// The share of frames within [limit].
  double within(double limit) => _total.isEmpty
      ? 1
      : _total.where((time) => time <= limit).length / _total.length;

  static const header =
      'time,screen,frames,median,95th,worst,build 95th,raster 95th,'
      'within 16.7,within 8.3,heat,memory MB';

  String row(DateTime at, String screen, {int? heat, required int memory}) => [
    at.toIso8601String().split('.').first,
    screen.replaceAll(',', ' '),
    frames,
    FrameTimes.at(_total, 0.5).toStringAsFixed(1),
    FrameTimes.at(_total, 0.95).toStringAsFixed(1),
    FrameTimes.at(_total, 1).toStringAsFixed(1),
    FrameTimes.at(_build, 0.95).toStringAsFixed(1),
    FrameTimes.at(_raster, 0.95).toStringAsFixed(1),
    '${(within(16.7) * 100).toStringAsFixed(1)}%',
    '${(within(8.3) * 100).toStringAsFixed(1)}%',
    heat ?? '',
    memory ~/ (1024 * 1024),
  ].join(',');
}

class FrameLog {
  FrameLog({this.folder = getApplicationDocumentsDirectory});

  static final instance = FrameLog();
  static const every = Duration(seconds: 10);

  final Future<Directory> Function() folder;
  final on = ValueNotifier(false);
  final _screens = ['Library'];
  var _times = FrameTimes();
  Timer? _timer;
  Future<void> _writing = Future.value();

  String get screen => _screens.last;

  /// A screen opened over the others; [left] when it closes.
  void entered(String screen) {
    _flush();
    _screens.add(screen);
  }

  void left(String screen) {
    _flush();
    final at = _screens.lastIndexOf(screen);
    if (at > 0) _screens.removeAt(at);
  }

  Future<File> file() async => File('${(await folder()).path}/frame-times.csv');

  /// Starts a new log.
  Future<void> start() async {
    if (on.value) return;
    await (await file()).writeAsString('${FrameTimes.header}\n');
    _times = FrameTimes();
    on.value = true;
    SchedulerBinding.instance.addTimingsCallback(_drawn);
    _timer = Timer.periodic(every, (_) => _flush());
  }

  /// Stops, and gives the log.
  Future<File> stop() async {
    if (on.value) {
      SchedulerBinding.instance.removeTimingsCallback(_drawn);
      _timer?.cancel();
      _flush();
      on.value = false;
    }
    await _writing;
    return file();
  }

  void _drawn(List<FrameTiming> timings) {
    for (final timing in timings) {
      add(
        timing.buildDuration.inMicroseconds / 1000,
        timing.rasterDuration.inMicroseconds / 1000,
      );
    }
  }

  @visibleForTesting
  void add(double build, double raster) => _times.add(build, raster);

  /// Writes a line for the screen, if anything was drawn: a page that keeps
  /// still draws nothing.
  void _flush() {
    if (!on.value || _times.frames == 0) return;
    final times = _times;
    final shown = screen;
    final now = DateTime.now();
    final memory = ProcessInfo.currentRss;
    _times = FrameTimes();
    _writing = _writing
        .then((_) async {
          final heat = await deviceHeat();
          await (await file()).writeAsString(
            '${times.row(now, shown, heat: heat, memory: memory)}\n',
            mode: FileMode.append,
          );
        })
        .catchError((Object _) {});
  }
}
