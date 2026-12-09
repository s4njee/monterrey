import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// The orientation a book is held in while it's open (backlog-tablet TAB-6).
enum HeldOrientation {
  portrait([DeviceOrientation.portraitUp, DeviceOrientation.portraitDown]),
  landscape([
    DeviceOrientation.landscapeLeft,
    DeviceOrientation.landscapeRight,
  ]);

  const HeldOrientation(this.orientations);

  /// Either way up: turning the tablet round still works, a quarter turn
  /// doesn't.
  final List<DeviceOrientation> orientations;

  static HeldOrientation of(Orientation orientation) =>
      orientation == Orientation.portrait ? portrait : landscape;

  static HeldOrientation? saved(String? name) =>
      HeldOrientation.values.asNameMap()[name];
}

/// Whether the app has the whole screen. In Split View, Stage Manager and
/// Android's split screen the window decides the orientation, so the lock
/// isn't offered there.
bool fillsScreen(BuildContext context) {
  final view = View.maybeOf(context);
  if (view == null) return false;
  final screen = view.display.size;
  final window = view.physicalSize;
  if (screen.isEmpty || window.isEmpty) return false;
  // Compared side for side whichever way the screen reports itself.
  final screenSides = [screen.shortestSide, screen.longestSide];
  final windowSides = [window.shortestSide, window.longestSide];
  return windowSides[0] >= screenSides[0] * 0.9 &&
      windowSides[1] >= screenSides[1] * 0.9;
}

/// Whether the system honours the app's orientation on this device. Android
/// 16 ignores it on screens 600 dp and wider for apps that target it, and
/// Android 17 leaves no way out; its quick settings have a rotation lock.
Future<bool> rotationLockWorks() async {
  if (Platform.isIOS) return true;
  if (!Platform.isAndroid) return false;
  try {
    final sdk = await const MethodChannel('dev.monterrey/device')
        .invokeMethod<int>('sdk');
    return sdk != null && sdk < 36;
  } catch (_) {
    return false;
  }
}

/// Holds [held], or lets the app rotate freely again with null.
///
/// iPadOS 26 ignores the app's orientations; it locks the one the iPad is in
/// now instead, so the reader asks only once the iPad is held that way.
Future<void> holdOrientation(HeldOrientation? held) async {
  if (Platform.isIOS) {
    await const MethodChannel('dev.monterrey/device')
        .invokeMethod<bool>('holdOrientation', held != null);
    return;
  }
  await SystemChrome.setPreferredOrientations(held?.orientations ?? const []);
}

/// What to ask of the system for a book held in [held], with the screen now
/// in [now]: on iOS the lock can only keep the current orientation, so it
/// waits until the iPad is turned the book's way.
HeldOrientation? orientationToAsk(
  HeldOrientation? held,
  Orientation now, {
  required bool canLock,
  required bool keepsCurrentOnly,
}) {
  if (!canLock || held == null) return null;
  if (keepsCurrentOnly && HeldOrientation.of(now) != held) return null;
  return held;
}
