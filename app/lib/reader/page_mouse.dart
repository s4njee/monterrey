import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

/// Counts a wheel's or trackpad's movement into page turns (B5.4), by the web
/// reader's rule (web/src/reader/ReaderShell.tsx): one turn for each push,
/// however far a trackpad then coasts.
class WheelTurns {
  static const distance = 38.0;
  static const quiet = Duration(milliseconds: 320);

  double _moved = 0;
  Duration? _last;

  /// Takes a movement [by] logical pixels at [at]; the turn it makes, or null.
  /// Down, or towards the end of the line, turns forward.
  bool? add(double by, Duration at) {
    if (by == 0) return null;
    final last = _last;
    if (last == null || at - last > quiet || _moved.sign != by.sign) _moved = 0;
    _last = at;
    if (_moved.abs() >= distance) return null; // still coasting
    _moved += by;
    return _moved.abs() >= distance ? by > 0 : null;
  }
}

/// A mouse or trackpad over the page (B5.4): the pointer hides while it's
/// still, and a scroll turns pages. It only listens, so the page still gets
/// everything.
class PageMouse extends StatefulWidget {
  const PageMouse({
    super.key,
    required this.rtl,
    required this.turns,
    required this.turn,
    required this.child,
  });

  final bool rtl;

  /// Whether a scroll turns the page now, rather than scrolling it.
  final ValueGetter<bool> turns;
  final void Function(bool forward) turn;
  final Widget child;

  static const hidesAfter = Duration(seconds: 2);

  @override
  State<PageMouse> createState() => _PageMouseState();
}

class _PageMouseState extends State<PageMouse> {
  static const _pages = MethodChannel('dev.monterrey/pages');
  final _wheel = WheelTurns();
  Timer? _still;
  bool _hidden = false;
  double _pan = 0;

  @override
  void initState() {
    super.initState();
    if (!Platform.isAndroid) return;
    // Android gives the mouse to the book's own view, not to Flutter
    // (MainActivity.kt): it says when it moved, and is told whether a scroll
    // turns the page.
    _pages.setMethodCallHandler((call) async {
      if (!mounted) return false;
      if (call.method == 'moved') _moved();
      if (call.method == 'scrolled') {
        final by = call.arguments as Map;
        _moved();
        _scrolled(
          Offset(by['dx'] as double, by['dy'] as double),
          Duration(microseconds: _clock.elapsedMicroseconds),
        );
      }
      return widget.turns();
    });
    _ask('watchMouse', true);
  }

  final _clock = Stopwatch()..start();

  @override
  void dispose() {
    _still?.cancel();
    if (Platform.isAndroid) {
      _pages.setMethodCallHandler(null);
      _ask('watchMouse', false);
      if (_hidden) _ask('hidePointer', false);
    }
    super.dispose();
  }

  void _ask(String method, bool value) => unawaited(
    _pages.invokeMethod<void>(method, value).catchError((Object _) {}),
  );

  void _show(bool hidden) {
    if (_hidden == hidden) return;
    // An iPad hides a still pointer itself.
    if (Platform.isAndroid) _ask('hidePointer', hidden);
    if (mounted) setState(() => _hidden = hidden);
  }

  void _moved() {
    _still?.cancel();
    _show(false);
    _still = Timer(PageMouse.hidesAfter, () => _show(true));
  }

  void _scrolled(Offset by, Duration at) {
    if (!widget.turns()) return;
    final sideways = by.dx.abs() > by.dy.abs();
    final distance = sideways ? (widget.rtl ? -by.dx : by.dx) : by.dy;
    final forward = _wheel.add(distance, at);
    if (forward != null) widget.turn(forward);
  }

  @override
  Widget build(BuildContext context) => MouseRegion(
    cursor: _hidden ? SystemMouseCursors.none : MouseCursor.defer,
    onEnter: (_) => _moved(),
    onHover: (_) => _moved(),
    onExit: (_) {
      _still?.cancel();
      _show(false);
    },
    child: Listener(
      behavior: HitTestBehavior.translucent,
      onPointerSignal: (event) {
        // With Ctrl it zooms, where the page can.
        if (event is! PointerScrollEvent ||
            HardwareKeyboard.instance.isControlPressed ||
            HardwareKeyboard.instance.isMetaPressed) {
          return;
        }
        _scrolled(event.scrollDelta, event.timeStamp);
      },
      // Two fingers on a trackpad. Sideways is a swipe, which the page takes
      // itself; up and down does nothing there.
      onPointerPanZoomStart: (_) => _pan = 0,
      onPointerPanZoomUpdate: (event) {
        final by = event.pan.dy - _pan;
        _pan = event.pan.dy;
        if (event.scale != 1 || event.pan.dx.abs() > event.pan.dy.abs()) return;
        _scrolled(Offset(0, -by), event.timeStamp);
      },
      child: widget.child,
    ),
  );
}
