import 'package:flutter/widgets.dart';

/// The app's binding, which can stop everything from moving as Remove animations
/// does, for e-ink screens (B12.7): sheets, dialogs and pages appear at once.
class StillBinding extends WidgetsFlutterBinding {
  static StillBinding? _instance;

  static StillBinding ensureInitialized() => _instance ??= StillBinding();

  bool still = false;

  @override
  bool get disableAnimations => still || super.disableAnimations;
}
