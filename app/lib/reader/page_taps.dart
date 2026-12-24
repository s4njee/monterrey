import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';

/// Notices quick taps with one finger on a book's page, without taking them
/// from it.
class QuickTaps extends StatefulWidget {
  const QuickTaps({super.key, required this.tapped, required this.child});

  /// A tap, in the window.
  final ValueChanged<Offset> tapped;
  final Widget child;

  @override
  State<QuickTaps> createState() => _QuickTapsState();
}

class _QuickTapsState extends State<QuickTaps> {
  final _down = <int>{};
  Offset _from = Offset.zero;
  Timer? _long;
  bool _tap = false;

  @override
  void dispose() {
    _long?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Listener(
    onPointerDown: (event) {
      _down.add(event.pointer);
      _tap = _down.length == 1;
      _from = event.position;
      // Held this long, it's a long press (selecting), not a tap.
      _long?.cancel();
      _long = Timer(kLongPressTimeout, () => _tap = false);
    },
    onPointerMove: (event) {
      if ((event.position - _from).distance > kTouchSlop) _tap = false;
    },
    onPointerCancel: (event) {
      _down.remove(event.pointer);
      _long?.cancel();
      _tap = false;
    },
    onPointerUp: (event) {
      _down.remove(event.pointer);
      _long?.cancel();
      if (_tap) widget.tapped(event.position);
      _tap = false;
    },
    child: widget.child,
  );
}

/// A drawing tapped in the page (drawings.js): its caption, and its picture
/// unless the page couldn't make one.
typedef Drawing = ({Uint8List? png, String caption});

/// Asks the page whether the tap just made was on a drawing. The page hears of
/// a tap after Flutter does, and takes a moment to draw, so it's asked until it
/// knows: [ask] answers as `__cafeDrawing` does.
Future<Drawing?> tappedDrawing(
  Future<String?> Function() ask, {
  Duration every = const Duration(milliseconds: 60),
}) async {
  for (var asked = 0, waiting = false; asked < (waiting ? 80 : 8); asked++) {
    final answer = await ask();
    if (answer == 'none') return null;
    if (answer == 'wait') {
      waiting = true;
    } else if (answer != null && answer.isNotEmpty) {
      final json = jsonDecode(answer) as Map<String, dynamic>;
      final png = json['png'] as String?;
      return (
        png: png == null ? null : base64Decode(png),
        caption: json['caption'] as String? ?? '',
      );
    }
    await Future<void>.delayed(every);
  }
  return null;
}

/// Two fingers moved apart or together over text change its size by one step
/// (B3.7).
class PinchSteps extends StatelessWidget {
  const PinchSteps({
    super.key,
    required this.started,
    required this.stepped,
    required this.ended,
    required this.child,
  });

  final VoidCallback started;

  /// Once for each pinch: whether the fingers moved apart.
  final ValueChanged<bool> stepped;
  final VoidCallback ended;
  final Widget child;

  @override
  Widget build(BuildContext context) => RawGestureDetector(
    gestures: {
      PinchRecognizer: GestureRecognizerFactoryWithHandlers<PinchRecognizer>(
        PinchRecognizer.new,
        (pinch) => pinch
          ..onStart = started
          ..onStep = stepped
          ..onEnd = ended,
      ),
    },
    child: child,
  );
}

/// Leaves the first finger to the page, and takes the second as it comes down.
class PinchRecognizer extends GestureRecognizer {
  PinchRecognizer() : super(supportedDevices: const {PointerDeviceKind.touch});

  /// How much further apart, or closer, the fingers get before it counts.
  static const _ratio = 1.15;
  static const _least = 24.0;

  VoidCallback? onStart;
  ValueChanged<bool>? onStep;
  VoidCallback? onEnd;

  final _fingers = <int, Offset>{};
  double _apart = 0;
  bool _pinching = false;
  bool _stepped = false;

  double get _distance {
    final [a, b, ...] = _fingers.values.toList();
    return (a - b).distance;
  }

  @override
  void addAllowedPointer(PointerDownEvent event) {
    _fingers[event.pointer] = event.position;
    GestureBinding.instance.pointerRouter.addRoute(event.pointer, _moved);
    if (_fingers.length == 1) return;
    GestureBinding.instance.gestureArena
        .add(event.pointer, this)
        .resolve(GestureDisposition.accepted);
    if (_fingers.length > 2) {
      _stepped = true; // three fingers are something else
      return;
    }
    _apart = max(_distance, 1);
    _stepped = false;
    if (!_pinching) {
      _pinching = true;
      onStart?.call();
    }
  }

  void _moved(PointerEvent event) {
    if (event is PointerUpEvent || event is PointerCancelEvent) {
      _lift(event.pointer);
      return;
    }
    if (event is! PointerMoveEvent) return;
    _fingers[event.pointer] = event.position;
    if (!_pinching || _stepped || _fingers.length != 2) return;
    final now = _distance;
    if ((now - _apart).abs() < _least) return;
    final wider = now > _apart;
    if ((wider ? now / _apart : _apart / max(now, 1)) < _ratio) return;
    _stepped = true;
    onStep?.call(wider);
  }

  void _lift(int pointer) {
    GestureBinding.instance.pointerRouter.removeRoute(pointer, _moved);
    _fingers.remove(pointer);
    if (_fingers.isNotEmpty || !_pinching) return;
    _pinching = false;
    onEnd?.call();
  }

  @override
  void acceptGesture(int pointer) {}

  @override
  void rejectGesture(int pointer) {}

  @override
  void dispose() {
    for (final pointer in _fingers.keys.toList()) {
      GestureBinding.instance.pointerRouter.removeRoute(pointer, _moved);
    }
    _fingers.clear();
    super.dispose();
  }

  @override
  String get debugDescription => 'pinch';
}
