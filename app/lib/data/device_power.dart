import 'package:flutter/services.dart';

const _device = MethodChannel('dev.monterrey/device');

/// Whether the device is in Low Power Mode, or Battery Saver on Android.
Future<bool> savingPower() async {
  try {
    return await _device.invokeMethod<bool>('savingPower') ?? false;
  } catch (_) {
    return false; // tests, and where it can't be known
  }
}

/// How warm the device is: 0 as usual, 1 warm, 2 hot, 3 critical; null where it
/// can't be known.
Future<int?> deviceHeat() async {
  try {
    return await _device.invokeMethod<int>('heat');
  } catch (_) {
    return null;
  }
}
