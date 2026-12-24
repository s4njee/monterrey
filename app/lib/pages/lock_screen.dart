// The app lock (backlog B14.10): what's shown until the device says it's you.
import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../data/device_lock.dart';
import '../theme/paper_theme.dart';
import '../ui/paper_widgets.dart';

/// Covers [child] while [lock] is locked, and in the app switcher. The pages
/// under it stay as they were.
class LockScreen extends StatefulWidget {
  const LockScreen({super.key, required this.lock, required this.child});

  final AppLock lock;
  final Widget child;

  @override
  State<LockScreen> createState() => _LockScreenState();
}

class _LockScreenState extends State<LockScreen> with WidgetsBindingObserver {
  bool _aside = false;
  bool _asked = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.lock.addListener(_changed);
    _ask();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.lock.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    setState(() {
      if (!widget.lock.locked) _asked = false;
    });
    _ask();
  }

  /// Asks once each time it locks; after that there's the button.
  void _ask() {
    if (!widget.lock.locked || _asked || _aside) return;
    _asked = true;
    unawaited(widget.lock.unlock());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    setState(() => _aside = state != AppLifecycleState.resumed);
    _ask();
  }

  @override
  Widget build(BuildContext context) {
    final locked = widget.lock.locked;
    final covered = locked || widget.lock.on && _aside;
    return Stack(
      children: [
        // Out of reach of a keyboard and a screen reader too.
        ExcludeFocus(
          excluding: covered,
          child: ExcludeSemantics(excluding: covered, child: widget.child),
        ),
        if (covered)
          Positioned.fill(
            child: Material(
              color: context.colors.bg,
              child: Center(
                child: locked
                    ? Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.lock_outline,
                            size: 36,
                            color: context.colors.textSecondary,
                          ),
                          const SizedBox(height: 16),
                          const Text('Cafe is locked', style: PaperText.body),
                          const SizedBox(height: 20),
                          PillButton.primary(
                            label: 'Unlock',
                            onPressed: () => unawaited(widget.lock.unlock()),
                          ),
                        ],
                      )
                    : null,
              ),
            ),
          ),
      ],
    );
  }
}
