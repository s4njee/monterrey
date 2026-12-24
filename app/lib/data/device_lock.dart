// Face ID, a fingerprint or the device's own passcode (backlog B14.10), to open
// the app and to unlock private shelves.
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:local_auth/local_auth.dart';

import 'local_library.dart';

/// Asks the person holding the device to prove they may use it.
class DeviceLock {
  const DeviceLock();

  /// Whether the device has a passcode, a fingerprint or a face to ask for.
  Future<bool> available({bool biometricOnly = false}) async {
    try {
      final auth = LocalAuthentication();
      return biometricOnly
          ? (await auth.getAvailableBiometrics()).isNotEmpty
          : await auth.isDeviceSupported();
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  Future<bool> ask(String reason, {bool biometricOnly = false}) async {
    try {
      return await LocalAuthentication().authenticate(
        localizedReason: reason,
        biometricOnly: biometricOnly,
        persistAcrossBackgrounding: true,
      );
    } on LocalAuthException {
      return false; // Cancelled, or too many tries.
    } on PlatformException {
      return false;
    }
  }
}

/// How long the app may be out of sight before it, and private shelves, lock.
const lockAfter = Duration(minutes: 1);

/// Whether the app asks before it opens. It's about this device, not an account.
class AppLock extends ChangeNotifier {
  AppLock(this._local, {this.device = const DeviceLock()});

  final LocalLibrary _local;
  final DeviceLock device;
  static const _place = ''; // No account's settings.

  bool on = false;
  bool locked = false;
  bool _asking = false;

  Future<void> load() async {
    on = await _local.setting(_place, 'appLock') == 'true';
    locked = on;
    notifyListeners();
  }

  /// Turns the lock on or off, once the device has said it's them. False when
  /// it hasn't.
  Future<bool> set(bool value) async {
    if (!await device.ask(
      value ? 'Lock Cafe on this device' : 'Stop locking Cafe',
    )) {
      return false;
    }
    on = value;
    await _local.setSetting(_place, 'appLock', '$value');
    notifyListeners();
    return true;
  }

  void lock() {
    if (!on || locked) return;
    locked = true;
    notifyListeners();
  }

  Future<void> unlock() async {
    if (!locked || _asking) return;
    _asking = true;
    try {
      // With no passcode left on the device there's nothing to ask for, and
      // nobody could ever open the app again.
      if (!await device.available() || await device.ask('Open Cafe')) {
        locked = false;
        notifyListeners();
      }
    } finally {
      _asking = false;
    }
  }
}
