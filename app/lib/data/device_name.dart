import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

/// What sign-in called every device before PR-3; such names are replaced by
/// the model once.
bool isOldDeviceName(String name) =>
    name == 'Monterrey on iOS' || name == 'Monterrey on Android';

/// This device's model ("Galaxy Tab S9", "iPad mini"), the name the server
/// shows in the device list and in "Continue from" prompts (PR-3).
Future<String> deviceModel() async {
  try {
    final model = await const MethodChannel('dev.monterrey/device')
        .invokeMethod<String>('model');
    if (model != null && model.trim().isNotEmpty) return fitDeviceName(model);
  } on PlatformException catch (_) {
  } on MissingPluginException catch (_) {}
  return Platform.isIOS ? 'iOS device' : 'Android device';
}

/// The server keeps up to 64 bytes of a name: cut whole characters to fit.
String fitDeviceName(String name) {
  var runes = name.trim().runes.toList();
  while (utf8.encode(String.fromCharCodes(runes)).length > 64) {
    runes = runes.sublist(0, runes.length - 1);
  }
  return String.fromCharCodes(runes).trim();
}
