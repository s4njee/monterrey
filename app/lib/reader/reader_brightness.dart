import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:screen_brightness/screen_brightness.dart';

/// The reader's brightness (backlog-tablet TAB-7), as a place on its slider,
/// 0 … 1. The top of the slider sets the screen's own brightness; the bottom
/// [dimBelow] of it keeps the screen at its lowest and lays a dark layer over
/// the page, for reading beside someone asleep.
const dimBelow = 0.2;

/// How dark the layer gets at the very bottom of the slider.
const maxDimming = 0.6;

/// The lowest the screen is asked for: 0 turns some Android screens off.
const _lowest = 0.01;

/// The screen brightness for a place on the slider.
double screenLevel(double value) => value <= dimBelow
    ? _lowest
    : (_lowest + (value - dimBelow) / (1 - dimBelow) * (1 - _lowest));

/// The darkness of the layer over the page for a place on the slider.
double dimming(double value) =>
    value >= dimBelow ? 0 : (dimBelow - value) / dimBelow * maxDimming;

/// The place on the slider for a screen brightness, for showing the system's.
double sliderFor(double level) =>
    dimBelow + level.clamp(0.0, 1.0) * (1 - dimBelow);

/// How the slider's value is read out and labelled.
String brightnessLabel(double value) => value < dimBelow
    ? 'Dimmed'
    : '${((value - dimBelow) / (1 - dimBelow) * 100).round()}%';

/// Sets the screen brightness while the reader is open. It changes only
/// this app's brightness: Android puts it on the app's window, and on iOS the
/// plugin hands the system's back when the app leaves the front.
class ReaderBrightness {
  ReaderBrightness({ScreenBrightness? screen})
    : _screen = screen ?? ScreenBrightness.instance;

  final ScreenBrightness _screen;
  double? _applied;
  bool _set = false;

  /// The system's brightness when the reader opened, as a place on the
  /// slider, for showing where "System" is. Null until it's known.
  static final system = ValueNotifier<double?>(null);

  Future<void> open() async {
    try {
      system.value = sliderFor(await _screen.system);
    } catch (_) {}
  }

  /// Applies [value] (a place on the slider), or the system's with null.
  void apply(double? value) {
    if (_set && value == _applied) return;
    _set = true;
    _applied = value;
    unawaited(
      (value == null
              ? _screen.resetApplicationScreenBrightness()
              : _screen.setApplicationScreenBrightness(screenLevel(value)))
          .catchError((Object _) {}),
    );
  }

  /// Leaving the reader: the system's brightness again.
  void close() {
    if (!_set || _applied == null) return;
    _applied = null;
    unawaited(
      _screen.resetApplicationScreenBrightness().catchError((Object _) {}),
    );
  }
}
