import 'dart:async';
import 'dart:math';

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/paper_theme.dart';

/// Where a tap on a page goes (backlog-tablet TAB-1). Every format follows
/// Readium's own rule, which EPUBs (and PDFs on iOS) get from its
/// `DirectionalNavigationAdapter`: the outer 30% on each side, and at least
/// 80 points, turns the page; the middle shows or hides the controls.
/// Right-to-left books turn forward on the left.
enum TapZone { back, forward, controls }

/// What a tap at the sides of a page does, chosen on each device (B5.3). The
/// middle always shows or hides the controls.
enum TapZones {
  sides('Turn either way'),
  forward('Turn forward'),
  off('Do nothing');

  const TapZones(this.label);

  final String label;

  /// Said under the choice.
  String get note => switch (this) {
    sides => 'Tap a side of the page to turn it, or the middle for controls.',
    forward =>
      'Tap either side to turn forward, for reading with one hand. Swipe to '
          'go back.',
    off => 'A tap anywhere shows the controls. Swipe to turn the page.',
  };
}

/// The share of the width each side's zone covers.
const tapEdgeShare = 0.3;

/// The narrowest a side's zone gets, in logical pixels.
const tapEdgeMinimum = 80.0;

/// How wide each side's zone is in a page [width].
double tapEdge(double width) =>
    min(max(width * tapEdgeShare, tapEdgeMinimum), width / 2);

/// The zone a tap [x] points from the left lands in, in a page [width].
TapZone tapZone(
  double x,
  double width, {
  required bool rtl,
  TapZones zones = TapZones.sides,
}) {
  final edge = tapEdge(width);
  final left = x < edge;
  if (!left && x < width - edge) return TapZone.controls;
  return switch (zones) {
    TapZones.sides => left == rtl ? TapZone.forward : TapZone.back,
    TapZones.forward => TapZone.forward,
    TapZones.off => TapZone.controls,
  };
}

/// The usual zones, until the reader chooses others.
TapZones usualTaps() => TapZones.sides;

/// Taps and swipes on the parts of a page the reader view doesn't cover: the
/// margins beside a reflowed or fixed-layout EPUB. Put it behind the view, so
/// it only sees what falls through. The zones are worked out over its own
/// width, which is the whole page.
class PageMargins extends StatelessWidget {
  const PageMargins({
    super.key,
    required this.rtl,
    required this.paged,
    required this.turn,
    required this.toggleControls,
    this.zones = usualTaps,
  });

  final ValueGetter<TapZones> zones;

  final bool rtl;

  /// False in scroll mode: taps then only show the controls, as on the page.
  final bool paged;
  final void Function(bool forward) turn;
  final VoidCallback toggleControls;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapUp: (details) {
        final zone = paged
            ? tapZone(
                details.localPosition.dx,
                constraints.maxWidth,
                rtl: rtl,
                zones: zones(),
              )
            : TapZone.controls;
        if (zone == TapZone.controls) {
          toggleControls();
        } else {
          turn(zone == TapZone.forward);
        }
      },
      onHorizontalDragEnd: paged
          ? (details) {
              final velocity = details.primaryVelocity ?? 0;
              if (velocity.abs() < 200) return;
              // A swipe towards the start of the line turns forward.
              turn(rtl ? velocity > 0 : velocity < 0);
            }
          : null,
    ),
  );
}

/// Tap turns over a reader view that doesn't turn pages on a tap itself (the
/// PDF navigator on Android). It only listens, so the view still gets every
/// touch: a drag, a long press or a second finger isn't a tap.
class TapTurns extends StatefulWidget {
  const TapTurns({
    super.key,
    required this.controls,
    required this.rtl,
    required this.turn,
    required this.child,
    this.zones = usualTaps,
    this.claim,
  });

  final ValueGetter<TapZones> zones;

  /// Asked about each tap first, with its place on the screen: true when it was
  /// for something on the page, such as a highlight, so it turns nothing.
  final Future<bool> Function(Offset global)? claim;

  final bool rtl;
  final void Function(bool forward) turn;

  /// Whether the reader's controls show. The view shows and hides them itself
  /// on a tap in the middle, but only hides them close to a side; without tap
  /// zones a tap there is like any other.
  final ValueNotifier<bool> controls;
  final Widget child;

  @override
  State<TapTurns> createState() => _TapTurnsState();
}

class _TapTurnsState extends State<TapTurns> {
  int? _pointer;
  Offset _origin = Offset.zero;
  Timer? _long;
  bool _moved = false;
  bool _shown = false;

  @override
  void dispose() {
    _long?.cancel();
    super.dispose();
  }

  Future<void> _tapped(PointerEvent event, double width) async {
    final shown = _shown;
    if (widget.claim case final claim?) {
      if (await claim(event.position)) {
        // The view may show or hide the controls for the same tap.
        widget.controls.value = shown;
        return;
      }
      if (!mounted) return;
    }
    final zone = tapZone(
      event.localPosition.dx,
      width,
      rtl: widget.rtl,
      zones: widget.zones(),
    );
    if (zone != TapZone.controls) {
      widget.turn(zone == TapZone.forward);
    } else if (widget.zones() == TapZones.off) {
      widget.controls.value = !shown;
    }
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => Listener(
      onPointerDown: (event) {
        if (_pointer != null) {
          _moved = true; // a second finger: a pinch, not a tap
          return;
        }
        _pointer = event.pointer;
        _origin = event.localPosition;
        _moved = false;
        _shown = widget.controls.value;
        // Held this long, it's a long press (selecting), not a tap.
        _long?.cancel();
        _long = Timer(kLongPressTimeout, () => _moved = true);
      },
      onPointerMove: (event) {
        if (event.pointer != _pointer) return;
        if ((event.localPosition - _origin).distance > kTouchSlop) {
          _moved = true;
        }
      },
      onPointerUp: (event) {
        if (event.pointer != _pointer) return;
        _pointer = null;
        _long?.cancel();
        if (!_moved) unawaited(_tapped(event, constraints.maxWidth));
      },
      onPointerCancel: (event) {
        if (event.pointer != _pointer) return;
        _pointer = null;
        _long?.cancel();
      },
      child: widget.child,
    ),
  );
}

/// Shows where taps go, for a few seconds, the first time a book is opened on
/// a tablet. A tap anywhere closes it, and doesn't reach the page.
class TapZonesHint extends StatefulWidget {
  const TapZonesHint({
    super.key,
    required this.rtl,
    required this.closed,
    this.zones = TapZones.sides,
  });

  final bool rtl;

  /// Not [TapZones.off], which has no zones to show.
  final TapZones zones;
  final VoidCallback closed;

  static const shownFor = Duration(seconds: 4);

  @override
  State<TapZonesHint> createState() => _TapZonesHintState();
}

class _TapZonesHintState extends State<TapZonesHint> {
  bool _visible = false;
  bool _closing = false;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() => _visible = true);
    });
    _timer = Timer(TapZonesHint.shownFor, _close);
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _close() {
    _timer?.cancel();
    if (!mounted || _closing) return;
    _closing = true;
    // Reduce Motion: no fade, so no end of one to wait for.
    if (MediaQuery.disableAnimationsOf(context)) {
      widget.closed();
      return;
    }
    setState(() => _visible = false);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final still = MediaQuery.disableAnimationsOf(context);
    final both = widget.zones == TapZones.forward;
    final back = widget.rtl || both ? 'Next page' : 'Previous page';
    final forward = widget.rtl && !both ? 'Previous page' : 'Next page';
    Widget zone(String label, Color tint, double? width) {
      // A solid chip, so the label reads over the book's own text.
      final text = Center(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: c.sheet,
              borderRadius: BorderRadius.circular(999),
              border: Border.all(color: c.sheetBorder),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              child: Text(
                label,
                textAlign: TextAlign.center,
                style: PaperText.label.copyWith(color: c.ink),
              ),
            ),
          ),
        ),
      );
      final box = ColoredBox(color: tint, child: text);
      return width == null
          ? Expanded(child: box)
          : SizedBox(width: width, child: box);
    }

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: _close,
      child: AnimatedOpacity(
        opacity: _visible ? 1 : 0,
        duration: still ? Duration.zero : PaperMotion.chromeFade,
        onEnd: () {
          if (!_visible) widget.closed();
        },
        child: Semantics(
          liveRegion: true,
          label:
              'Tap the left or right side of the page to turn it, '
              'and the middle to show the controls.',
          child: ExcludeSemantics(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final edge = tapEdge(constraints.maxWidth);
                final side = c.accent.withValues(alpha: 0.2);
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    zone(back, side, edge),
                    zone(
                      'Show or hide the controls',
                      c.ink.withValues(alpha: 0.05),
                      null,
                    ),
                    zone(forward, side, edge),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

/// Takes the taps at the sides of a view whose own zones can't be changed
/// (fixed-layout EPUBs), while the reader has chosen others (B5.3). The view
/// still gets every drag, pinch and long press, and all taps in the middle.
/// With the usual zones it takes nothing.
class SideTaps extends StatelessWidget {
  const SideTaps({
    super.key,
    required this.rtl,
    required this.zones,
    required this.turn,
    required this.toggleControls,
    required this.child,
    this.all = _never,
  });

  static bool _never() => false;

  /// Whether to take them with the usual zones too: the app's turns slide or
  /// fade, and the view's own don't (B3.12).
  final ValueGetter<bool> all;

  final bool rtl;
  final ValueGetter<TapZones> zones;
  final void Function(bool forward) turn;
  final VoidCallback toggleControls;
  final Widget child;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => RawGestureDetector(
      behavior: HitTestBehavior.translucent,
      gestures: {
        _SideTap: GestureRecognizerFactoryWithHandlers<_SideTap>(_SideTap.new, (
          tap,
        ) {
          tap
            ..takes = ((x) =>
                (zones() != TapZones.sides || all()) &&
                tapZone(x, constraints.maxWidth, rtl: rtl) != TapZone.controls)
            ..onTapUp = (details) => switch (tapZone(
              details.localPosition.dx,
              constraints.maxWidth,
              rtl: rtl,
              zones: zones(),
            )) {
              TapZone.controls => toggleControls(),
              TapZone.forward => turn(true),
              TapZone.back => turn(false),
            };
        }),
      },
      child: child,
    ),
  );
}

class _SideTap extends TapGestureRecognizer {
  bool Function(double x) takes = (_) => false;

  @override
  bool isPointerAllowed(PointerDownEvent event) =>
      takes(event.localPosition.dx) && super.isPointerAllowed(event);

  Duration _downAt = Duration.zero;

  @override
  void addAllowedPointer(PointerDownEvent event) {
    _downAt = event.timeStamp;
    super.addAllowedPointer(event);
  }

  /// Claims the tap as the finger lifts: left open, it goes to the innermost
  /// view, which is the book's.
  @override
  void handlePrimaryPointer(PointerEvent event) {
    if (event is PointerUpEvent) {
      resolve(
        event.timeStamp - _downAt < kLongPressTimeout
            ? GestureDisposition.accepted
            : GestureDisposition.rejected,
      );
    }
    super.handlePrimaryPointer(event);
  }
}

/// Whether Readium for Android shows a reflowable book as vertical text
/// (B3.4). Its settings resolver then forces scrolling, whatever the reader
/// chose, and its tap handler ignores taps while scrolling, so the app turns
/// the page on an edge tap itself ([EdgeTaps]). Readium's rule: a Chinese,
/// Japanese or Korean book read right to left.
bool readiumScrollsVerticalText({
  required List<String> languages,
  required bool rtl,
  required bool fixed,
}) {
  if (fixed || !rtl || languages.isEmpty) return false;
  final primary = languages.first.toLowerCase().split(RegExp('[-_]')).first;
  return const {'ja', 'zh', 'ko'}.contains(primary);
}

/// Turns the page on a tap at either edge of a view that doesn't do it
/// itself. A [Listener], so the view still gets every touch: drags, long
/// presses and selection are left alone.
class EdgeTaps extends StatefulWidget {
  const EdgeTaps({
    super.key,
    required this.rtl,
    required this.turn,
    required this.child,
    this.zones = usualTaps,
  });

  final ValueGetter<TapZones> zones;

  final bool rtl;
  final void Function(bool forward) turn;
  final Widget child;

  @override
  State<EdgeTaps> createState() => _EdgeTapsState();
}

class _EdgeTapsState extends State<EdgeTaps> {
  /// Where each pointer went down; a long press drops it.
  final _downs = <int, (Offset, Timer)>{};

  void _drop(int pointer) => _downs.remove(pointer)?.$2.cancel();

  @override
  void dispose() {
    for (final (_, timer) in _downs.values) {
      timer.cancel();
    }
    super.dispose();
  }

  void _up(PointerUpEvent event) {
    final down = _downs[event.pointer];
    _drop(event.pointer);
    final width = context.size?.width;
    if (down == null || width == null) return;
    if ((event.localPosition - down.$1).distance > kTouchSlop) return;
    final zone = tapZone(
      event.localPosition.dx,
      width,
      rtl: widget.rtl,
      zones: widget.zones(),
    );
    if (zone != TapZone.controls) widget.turn(zone == TapZone.forward);
  }

  @override
  Widget build(BuildContext context) => Listener(
    onPointerDown: (event) {
      _drop(event.pointer);
      _downs[event.pointer] = (
        event.localPosition,
        Timer(kLongPressTimeout, () => _drop(event.pointer)),
      );
    },
    onPointerMove: (event) {
      final down = _downs[event.pointer];
      if (down != null &&
          (event.localPosition - down.$1).distance > kTouchSlop) {
        _drop(event.pointer);
      }
    },
    onPointerUp: _up,
    onPointerCancel: (event) => _drop(event.pointer),
    child: widget.child,
  );
}
