import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monterrey/reader/spreads.dart';
import 'package:monterrey/reader/tap_zones.dart';

/// Right-to-left and vertical books in the app (B3.4).
void main() {
  test('Readium pairs fixed-layout pages: cover alone, then two by two', () {
    // Pages 0 | 1 2 | 3 4 | 5 6.
    expect(spreadTurnTarget(0, 7, forward: true), 1);
    expect(spreadTurnTarget(1, 7, forward: true), 3, reason: 'not 2');
    expect(spreadTurnTarget(2, 7, forward: true), 3);
    expect(spreadTurnTarget(3, 7, forward: false), 1);
    expect(spreadTurnTarget(4, 7, forward: false), 1);
    expect(spreadTurnTarget(1, 7, forward: false), 0);
    expect(spreadTurnTarget(0, 7, forward: false), isNull);
    expect(spreadTurnTarget(5, 7, forward: true), isNull);
    expect(spreadTurnTarget(-1, 7, forward: true), isNull);
  });

  test('vertical text, as Readium decides it: CJK read right to left', () {
    bool vertical(String language, {bool rtl = true, bool fixed = false}) =>
        readiumScrollsVerticalText(
          languages: [language],
          rtl: rtl,
          fixed: fixed,
        );
    expect(vertical('ja'), isTrue);
    expect(vertical('zh-Hant'), isTrue);
    expect(vertical('ko_KR'), isTrue);
    expect(vertical('ja', rtl: false), isFalse);
    expect(vertical('ja', fixed: true), isFalse);
    expect(vertical('ar'), isFalse);
    expect(vertical('he'), isFalse);
    expect(
      readiumScrollsVerticalText(languages: [], rtl: true, fixed: false),
      isFalse,
    );
  });

  group('edge taps over vertical text', () {
    Future<List<bool>> taps(
      WidgetTester tester,
      Future<void> Function(WidgetTester) act,
    ) async {
      final turns = <bool>[];
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: EdgeTaps(
            rtl: true,
            turn: turns.add,
            // Hit-testable, as the reader view is.
            child: const ColoredBox(
              color: Color(0xFFFFFFFF),
              child: SizedBox(width: 800, height: 600),
            ),
          ),
        ),
      );
      await act(tester);
      await tester.pump(const Duration(seconds: 1));
      return turns;
    }

    testWidgets('the left edge is forward, the right edge back', (
      tester,
    ) async {
      expect(
        await taps(tester, (t) async {
          await t.tapAt(const Offset(40, 300));
          await t.tapAt(const Offset(780, 300));
        }),
        [true, false],
      );
    });

    testWidgets('the middle, drags and long presses turn nothing', (
      tester,
    ) async {
      expect(
        await taps(tester, (t) async {
          await t.tapAt(const Offset(400, 300));
          await t.dragFrom(const Offset(40, 300), const Offset(200, 0));
          final press = await t.startGesture(const Offset(40, 300));
          await t.pump(kLongPressTimeout + const Duration(milliseconds: 100));
          await press.up();
        }),
        isEmpty,
      );
    });
  });
}
