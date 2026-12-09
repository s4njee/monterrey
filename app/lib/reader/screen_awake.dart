import 'dart:async';

import 'package:wakelock_plus/wakelock_plus.dart';

/// How long the screen stays on after the last page turn or touch in a reader
/// (backlog-tablet TAB-5): long enough for a slow page, short enough that a
/// tablet left on the sofa still sleeps.
const readerAwakeTimeout = Duration(minutes: 10);

/// Keeps the screen on while a book is open, in every format.
///
/// The system wakelock is one flag for the whole app. flutter_readium also sets
/// it: on when its reader view opens and on every touch, off 30 minutes after
/// the last touch and when the view closes. This resets its own timer on every
/// touch too, so the shorter timeout here is the one that counts, and it covers
/// the comic reader, which has no wakelock of its own.
class ScreenAwake {
  ScreenAwake({
    this.timeout = readerAwakeTimeout,
    Future<void> Function(bool on)? setLock,
  }) : _setLock = setLock ?? ((on) => WakelockPlus.toggle(enable: on));

  final Duration timeout;
  final Future<void> Function(bool on) _setLock;
  Timer? _timer;
  bool _on = false;
  bool _closed = false;

  /// Whether this has the screen held on.
  bool get on => _on;

  /// A page turn, a touch or the reader opening: keep the screen on for
  /// [timeout] from now.
  void activity() {
    if (_closed) return;
    _timer?.cancel();
    _timer = Timer(timeout, release);
    // Set again even when already on: flutter_readium may have turned it off.
    _on = true;
    unawaited(_setLock(true).catchError((Object _) {}));
  }

  /// Lets the screen sleep at once: the timeout passed, or the app went to
  /// the background.
  void release() {
    _timer?.cancel();
    _timer = null;
    // Turned off even if this didn't turn it on: flutter_readium may have.
    _on = false;
    unawaited(_setLock(false).catchError((Object _) {}));
  }

  /// Leaving the reader.
  void close() {
    release();
    _closed = true;
  }
}
