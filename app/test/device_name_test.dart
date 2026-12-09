import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:monterrey/data/device_name.dart';

void main() {
  test('names before PR-3 are replaced once', () {
    expect(isOldDeviceName('Monterrey on Android'), isTrue);
    expect(isOldDeviceName('Monterrey on iOS'), isTrue);
    expect(isOldDeviceName('Galaxy Tab S9'), isFalse);
  });

  test('a name fits the server’s 64 bytes without splitting a character', () {
    expect(fitDeviceName('  iPad mini  '), 'iPad mini');
    final long = fitDeviceName('é' * 40);
    expect(utf8.encode(long).length, 64);
    expect(long, 'é' * 32);
    expect(utf8.encode(fitDeviceName('a${'é' * 40}')).length, 63);
  });
}
