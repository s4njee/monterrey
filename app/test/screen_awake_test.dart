import 'package:flutter_test/flutter_test.dart';
import 'package:monterrey/reader/screen_awake.dart';

void main() {
  testWidgets('the screen stays on for the timeout after the last activity', (
    tester,
  ) async {
    final calls = <bool>[];
    final awake = ScreenAwake(
      timeout: const Duration(minutes: 10),
      setLock: (on) async => calls.add(on),
    );
    awake.activity();
    expect(awake.on, isTrue);
    await tester.pump(const Duration(minutes: 9));
    // A page turn or touch starts the ten minutes again.
    awake.activity();
    await tester.pump(const Duration(minutes: 9));
    expect(awake.on, isTrue);
    await tester.pump(const Duration(minutes: 1, seconds: 1));
    expect(awake.on, isFalse);
    expect(calls, [true, true, false]);
  });

  testWidgets('the background and leaving the reader release it at once', (
    tester,
  ) async {
    final calls = <bool>[];
    final awake = ScreenAwake(setLock: (on) async => calls.add(on));
    awake.activity();
    awake.release();
    expect(awake.on, isFalse);
    awake.activity();
    awake.close();
    // Nothing turns it on again after the reader has closed, and the old
    // timer is gone.
    awake.activity();
    await tester.pump(readerAwakeTimeout * 2);
    expect(calls, [true, false, true, false]);
  });

  test('ten minutes by default', () {
    expect(readerAwakeTimeout, const Duration(minutes: 10));
  });
}
