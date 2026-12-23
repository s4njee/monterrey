import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../theme/paper_theme.dart';

/// Whether something the reader asked for is taking long enough to say so
/// (backlog B16.8). Most is done before anyone would notice.
class SlowWork extends ValueNotifier<bool> {
  SlowWork() : super(false);

  static const after = Duration(milliseconds: 300);

  int _going = 0;
  Timer? _timer;
  bool _gone = false;

  Future<void> watch(Future<void> work) async {
    _going++;
    _timer ??= Timer(after, () => value = true);
    try {
      await work;
    } finally {
      if (--_going == 0 && !_gone) {
        _timer?.cancel();
        _timer = null;
        value = false;
      }
    }
  }

  @override
  void dispose() {
    _gone = true;
    _timer?.cancel();
    super.dispose();
  }
}

/// A thin moving line while [work] goes on, which takes no touches.
class SlowWorkLine extends StatelessWidget {
  const SlowWorkLine({super.key, required this.work});
  final SlowWork work;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: ValueListenableBuilder(
      valueListenable: work,
      builder: (context, slow, _) => slow
          ? LinearProgressIndicator(
              minHeight: 2,
              color: context.colors.accent,
              backgroundColor: Colors.transparent,
              semanticsLabel: 'Applying the reading settings',
            )
          : const SizedBox(height: 2),
    ),
  );
}
