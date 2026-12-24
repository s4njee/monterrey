import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';

/// Where a pencil's drag has got to.
enum PencilStep { start, move, end, cancel }

/// Tells the page where the pencil is, in the window. The answer to a start is
/// whether it's on text; the rest of the drag is dropped when it isn't.
typedef PencilTold = Future<bool> Function(PencilStep step, Offset at);

/// Drags with a pencil or stylus highlight instead of turning the page (B7.5).
///
/// Readium's plugin doesn't say what touched its page, but Flutter sees every
/// touch first and knows. A drag with a pencil is kept from the page and told
/// to [told]. A pencil's tap or long press, and all a finger does, go to the
/// page as before.
class PencilDrags extends StatefulWidget {
  const PencilDrags({super.key, required this.told, required this.child});

  final PencilTold told;
  final Widget child;

  @override
  State<PencilDrags> createState() => _PencilDragsState();
}

class _PencilDragsState extends State<PencilDrags> {
  /// The steps are told one after another; places in between are skipped while
  /// the page is busy.
  Future<void> _telling = Future.value();
  Offset? _next;
  bool _onText = false;

  void _start(Offset at) {
    _next = null;
    _then(() async => _onText = await widget.told(PencilStep.start, at));
  }

  void _move(Offset at) {
    final waiting = _next != null;
    _next = at;
    if (!waiting) _then(_tellMove);
  }

  Future<void> _tellMove() async {
    final at = _next;
    _next = null;
    if (at != null && _onText) await widget.told(PencilStep.move, at);
  }

  void _finish(PencilStep step, Offset at) => _then(() async {
    _next = null;
    if (!_onText) return;
    _onText = false;
    await widget.told(step, at);
  });

  void _then(Future<void> Function() tell) => _telling = _telling
      .then((_) => tell())
      .catchError((Object _) {}); // the page has gone

  @override
  Widget build(BuildContext context) => RawGestureDetector(
    gestures: {
      PencilDragRecognizer:
          GestureRecognizerFactoryWithHandlers<PencilDragRecognizer>(
            PencilDragRecognizer.new,
            (drag) => drag
              ..onStart = _start
              ..onMove = _move
              ..onFinish = _finish,
          ),
    },
    child: widget.child,
  );
}

/// Takes a pencil's touch once it moves, and leaves one that stays put.
class PencilDragRecognizer extends OneSequenceGestureRecognizer {
  PencilDragRecognizer()
    : super(supportedDevices: const {PointerDeviceKind.stylus});

  /// Less than for a finger: a pencil's point is steady.
  static const _slop = 6.0;

  /// The page's own long press starts here.
  static const _held = Duration(milliseconds: 300);

  void Function(Offset at)? onStart;
  void Function(Offset at)? onMove;
  void Function(PencilStep step, Offset at)? onFinish;

  int? _pointer;
  Offset _down = Offset.zero;
  Offset _at = Offset.zero;
  bool _ours = false;
  Timer? _still;

  @override
  bool isPointerAllowed(PointerDownEvent event) =>
      _pointer == null && super.isPointerAllowed(event);

  @override
  void addAllowedPointer(PointerDownEvent event) {
    super.addAllowedPointer(event);
    _pointer = event.pointer;
    _down = _at = event.position;
    _ours = false;
    _still = Timer(_held, () => resolve(GestureDisposition.rejected));
  }

  @override
  void handleEvent(PointerEvent event) {
    if (event.pointer != _pointer) return;
    if (event is PointerMoveEvent) {
      _at = event.position;
      if (_ours) {
        onMove?.call(_at);
      } else if ((_at - _down).distance > _slop) {
        resolve(GestureDisposition.accepted);
      }
    } else if (event is PointerUpEvent || event is PointerCancelEvent) {
      if (_ours) {
        onFinish?.call(
          event is PointerUpEvent ? PencilStep.end : PencilStep.cancel,
          event is PointerUpEvent ? event.position : _at,
        );
      } else {
        resolve(GestureDisposition.rejected);
      }
      stopTrackingPointer(event.pointer);
    }
  }

  @override
  void acceptGesture(int pointer) {
    if (pointer != _pointer || _ours) return;
    _still?.cancel();
    // Alone in the arena a touch is given at once, before it has moved.
    _ours = true;
    onStart?.call(_down);
    if (_at != _down) onMove?.call(_at);
  }

  @override
  void rejectGesture(int pointer) {
    _still?.cancel();
    if (pointer != _pointer) return;
    if (_ours) onFinish?.call(PencilStep.cancel, _at);
    stopTrackingPointer(pointer);
  }

  @override
  void didStopTrackingLastPointer(int pointer) {
    _still?.cancel();
    _pointer = null;
    _ours = false;
  }

  @override
  void dispose() {
    _still?.cancel();
    super.dispose();
  }

  @override
  String get debugDescription => 'pencil drag';
}
