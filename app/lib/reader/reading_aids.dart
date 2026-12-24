import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../data/reading_settings.dart';
import '../theme/paper_theme.dart';

/// The reading aids (B3.11): a ruler over the lines being read, and scrolling
/// by itself. In an EPUB they work in the book's own pages
/// (assets/reader/aids.js).
abstract final class ReadingAids {
  static const rulerMost = 5;
  static const speeds = 10;
  static const usualSpeed = 4;

  /// Pixels a second at a speed: each step is a third faster. The web's are the
  /// same (web/src/reader/readingAids.ts).
  static double pace(int speed) => 10 * pow(1.35, speed - 1).toDouble();

  static const _pages = MethodChannel('dev.monterrey/pages');

  /// Asks the page on the screen, or tells them all, which answers nothing.
  static Future<String> page(
    Map<String, Object?> ask, {
    bool all = false,
  }) async =>
      await _pages.invokeMethod<String>('aid', {
        'ask': jsonEncode(ask),
        'all': all,
      }) ??
      '';

  /// Whether a field in the book's own page has the keyboard (B5.1).
  static Future<bool> typing() async => await page({'typing': true}) == 'yes';

  /// What the tap just made was for: 'ruler', 'forward', 'back', or null when
  /// the page or Readium saw to it. The page hears of a tap after Flutter does.
  static Future<String?> tapped() async {
    for (var asked = 0; asked < 12; asked++) {
      final answer = await page({'tap': true});
      if (answer == 'none') return null;
      if (answer.isNotEmpty) return answer;
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
    return null;
  }
}

/// How scrolling by itself goes: at the end of the chapter or the book, still
/// going, or not possible now.
enum Rolling { on, end, off }

/// Fades the page to its own colour and back while it turns (B3.12): soft, with
/// nothing moving. Over the page rather than of it, since an EPUB's is a native
/// view.
class PageFade extends StatefulWidget {
  const PageFade({
    super.key,
    required this.color,
    required this.on,
    required this.child,
  });

  final ValueGetter<Color> color;

  /// False on an e-ink screen, which would show the steps.
  final bool on;
  final Widget child;

  /// Turns the page with [act], faded when that's the reader's [choice].
  static Future<void> turn(
    BuildContext? context,
    PageTurn choice,
    Future<void> Function() act,
  ) {
    final fade = choice == PageTurn.fade && context != null && context.mounted
        ? context.findAncestorStateOfType<_PageFadeState>()
        : null;
    return fade == null ? act() : fade._turn(act);
  }

  @override
  State<PageFade> createState() => _PageFadeState();
}

class _PageFadeState extends State<PageFade>
    with SingleTickerProviderStateMixin {
  late final _cover = AnimationController(
    vsync: this,
    // Remove animations and Reduce Motion are about movement: this has none.
    animationBehavior: AnimationBehavior.preserve,
    duration: const Duration(milliseconds: 90),
    reverseDuration: const Duration(milliseconds: 180),
  );
  bool _turning = false;

  @override
  void dispose() {
    _cover.dispose();
    super.dispose();
  }

  Future<void> _turn(Future<void> Function() act) async {
    // Turning fast, the pages just change.
    if (!widget.on || _turning) return act();
    _turning = true;
    try {
      await _cover.forward().orCancel.catchError((Object _) {});
      await act();
      // A native view shows its new page a moment after.
      await Future<void>.delayed(const Duration(milliseconds: 50));
    } finally {
      _turning = false;
      if (mounted) unawaited(_cover.reverse());
    }
  }

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      widget.child,
      AnimatedBuilder(
        animation: _cover,
        builder: (context, _) => _cover.isDismissed
            ? const SizedBox.shrink()
            : IgnorePointer(
                child: ColoredBox(
                  color: widget.color().withValues(alpha: _cover.value),
                ),
              ),
      ),
    ],
  );
}

/// Scrolls a book by itself, with its pause and speed on the page (B3.11).
/// [roll] is asked every half second: it keeps the page going at a pace, in
/// pixels a second, and stops it with 0.
class AutoScrollBar extends StatefulWidget {
  const AutoScrollBar({
    super.key,
    required this.speed,
    required this.setSpeed,
    required this.roll,
    required this.onward,
    required this.held,
    required this.colors,
  });

  final int speed;
  final ValueChanged<int> setSpeed;
  final Future<Rolling> Function(double pace) roll;

  /// Goes on to the next chapter; at the end of the book nothing happens.
  final Future<void> Function() onward;

  /// Whether a finger is on the page, which then decides where it goes.
  final ValueGetter<bool> held;
  final PaperColors colors;

  @override
  State<AutoScrollBar> createState() => AutoScrollBarState();
}

class AutoScrollBarState extends State<AutoScrollBar>
    with WidgetsBindingObserver {
  Timer? _timer;
  bool _asking = false;
  int _ends = 0;
  bool get playing => _timer != null;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didUpdateWidget(AutoScrollBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.speed != widget.speed && playing) unawaited(_ask());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.hidden) pause();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (playing) unawaited(_stop());
    super.dispose();
  }

  void toggle() => playing ? pause() : _play();

  void _play() {
    _ends = 0;
    setState(() {
      _timer = Timer.periodic(
        const Duration(milliseconds: 500),
        (_) => unawaited(_ask()),
      );
    });
    unawaited(_ask());
  }

  void pause() {
    if (!playing) return;
    unawaited(_stop());
    if (mounted) setState(() {});
  }

  Future<void> _stop() async {
    _timer?.cancel();
    _timer = null;
    await widget.roll(0).catchError((Object _) => Rolling.off);
  }

  Future<void> _ask() async {
    if (_asking || widget.held()) return;
    _asking = true;
    try {
      final now = await widget.roll(ReadingAids.pace(widget.speed));
      if (!playing) {
        await _stop(); // paused as it was asked
      } else if (now == Rolling.on) {
        _ends = 0;
      } else if (now == Rolling.end) {
        // The next chapter takes a moment to come. None: the book is over.
        if (_ends == 0) await widget.onward();
        if (++_ends > 4) pause();
      }
    } catch (_) {
      // The page has gone or isn't there yet: asked again.
    } finally {
      _asking = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.colors;
    Widget button(IconData icon, String label, VoidCallback? act) => IconButton(
      icon: Icon(icon),
      tooltip: label,
      color: c.ink,
      onPressed: act,
    );
    return Semantics(
      container: true,
      label: 'Automatic scrolling',
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: c.sheet,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: c.line),
        ),
        child: Material(
          type: MaterialType.transparency,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              button(
                playing ? Icons.pause : Icons.play_arrow,
                playing ? 'Pause' : 'Scroll',
                toggle,
              ),
              button(
                Icons.remove,
                'Slower',
                widget.speed <= 1
                    ? null
                    : () => widget.setSpeed(widget.speed - 1),
              ),
              Semantics(
                label: 'Speed ${widget.speed}',
                excludeSemantics: true,
                child: SizedBox(
                  width: 24,
                  child: Text(
                    '${widget.speed}',
                    textAlign: TextAlign.center,
                    style: PaperText.label.copyWith(color: c.ink),
                  ),
                ),
              ),
              button(
                Icons.add,
                'Faster',
                widget.speed >= ReadingAids.speeds
                    ? null
                    : () => widget.setSpeed(widget.speed + 1),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
