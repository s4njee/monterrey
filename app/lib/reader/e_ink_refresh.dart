import 'dart:async';

import 'package:material_ui/material_ui.dart';

/// Redraws the whole screen every few page turns (B12.7). An e-ink screen keeps
/// traces of earlier pages; all black, then all white, clears them.
class EInkRefresh extends StatefulWidget {
  const EInkRefresh({super.key, required this.turns, required this.every});

  /// Page turns so far.
  final ValueNotifier<int> turns;

  /// How many turns there are between two redraws; 0 for none.
  final int every;

  /// Long enough for a slow screen to show each of the two.
  static const step = Duration(milliseconds: 150);

  @override
  State<EInkRefresh> createState() => _EInkRefreshState();
}

class _EInkRefreshState extends State<EInkRefresh> {
  int _last = 0;
  Color? _color;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _last = widget.turns.value;
    widget.turns.addListener(_turned);
  }

  @override
  void dispose() {
    widget.turns.removeListener(_turned);
    _timer?.cancel();
    super.dispose();
  }

  void _turned() {
    if (widget.every == 0 || widget.turns.value - _last < widget.every) return;
    _last = widget.turns.value;
    _show(Colors.black, () => _show(Colors.white, () => _show(null)));
  }

  void _show(Color? color, [VoidCallback? next]) {
    _timer?.cancel();
    setState(() => _color = color);
    if (next != null) _timer = Timer(EInkRefresh.step, next);
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: switch (_color) {
      final color? => ColoredBox(color: color, child: const SizedBox.expand()),
      null => const SizedBox.expand(),
    },
  );
}
