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

/// The share of the width each side's zone covers.
const tapEdgeShare = 0.3;

/// The narrowest a side's zone gets, in logical pixels.
const tapEdgeMinimum = 80.0;

/// How wide each side's zone is in a page [width].
double tapEdge(double width) =>
    min(max(width * tapEdgeShare, tapEdgeMinimum), width / 2);

/// The zone a tap [x] points from the left lands in, in a page [width].
TapZone tapZone(double x, double width, {required bool rtl}) {
  final edge = tapEdge(width);
  if (x < edge) return rtl ? TapZone.forward : TapZone.back;
  if (x >= width - edge) return rtl ? TapZone.back : TapZone.forward;
  return TapZone.controls;
}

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
  });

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
            ? tapZone(details.localPosition.dx, constraints.maxWidth, rtl: rtl)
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
    required this.rtl,
    required this.turn,
    required this.child,
  });

  final bool rtl;
  final void Function(bool forward) turn;
  final Widget child;

  @override
  State<TapTurns> createState() => _TapTurnsState();
}

class _TapTurnsState extends State<TapTurns> {
  int? _pointer;
  Offset _origin = Offset.zero;
  Timer? _long;
  bool _moved = false;

  @override
  void dispose() {
    _long?.cancel();
    super.dispose();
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
        if (_moved) return;
        final zone = tapZone(
          event.localPosition.dx,
          constraints.maxWidth,
          rtl: widget.rtl,
        );
        if (zone != TapZone.controls) widget.turn(zone == TapZone.forward);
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
  const TapZonesHint({super.key, required this.rtl, required this.closed});

  final bool rtl;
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
    final back = widget.rtl ? 'Next page' : 'Previous page';
    final forward = widget.rtl ? 'Previous page' : 'Next page';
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
