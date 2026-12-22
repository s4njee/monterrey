import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monterrey/reader/page_mouse.dart';

/// Turning pages with a wheel, and the pointer over the page (B5.4).
void main() {
  Duration ms(int n) => Duration(milliseconds: n);

  group('WheelTurns', () {
    test('a notch turns once, and the next one again', () {
      final wheel = WheelTurns();
      expect(wheel.add(64, ms(0)), isTrue);
      expect(wheel.add(-64, ms(100)), isFalse); // the other way, at once
      expect(wheel.add(64, ms(1000)), isTrue);
    });

    test('a trackpad’s small steps add up, and coasting doesn’t turn', () {
      final wheel = WheelTurns();
      final turns = [for (var i = 0; i < 40; i++) wheel.add(10, ms(i * 16))]
          .nonNulls;
      expect(turns, [true]);
      expect(wheel.add(10, ms(5000)), isNull); // a new push starts from nothing
    });
  });

  Future<(TestPointer, List<bool>)> pump(
    WidgetTester tester, {
    bool rtl = false,
    bool Function()? turns,
  }) async {
    final turned = <bool>[];
    await tester.pumpWidget(
      MaterialApp(
        home: PageMouse(
          rtl: rtl,
          turns: turns ?? () => true,
          turn: turned.add,
          child: const ColoredBox(color: Color(0xffffffff)),
        ),
      ),
    );
    final mouse = TestPointer(1, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(mouse.hover(const Offset(300, 300)));
    await tester.pump();
    return (mouse, turned);
  }

  testWidgets('a scroll turns the page, sideways by its direction', (
    tester,
  ) async {
    final (mouse, turned) = await pump(tester, rtl: true);
    await tester.sendEventToBinding(mouse.scroll(const Offset(0, 64)));
    await tester.sendEventToBinding(
      mouse.scroll(const Offset(64, 0), timeStamp: ms(900)),
    );
    expect(turned, [true, false]);
  });

  testWidgets('with Ctrl, or where the page scrolls, it doesn’t', (
    tester,
  ) async {
    var turns = true;
    final (mouse, turned) = await pump(tester, turns: () => turns);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendEventToBinding(mouse.scroll(const Offset(0, 64)));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    turns = false;
    await tester.sendEventToBinding(
      mouse.scroll(const Offset(0, 64), timeStamp: ms(900)),
    );
    expect(turned, isEmpty);
  });

  testWidgets('a still pointer hides, and shows when it moves', (tester) async {
    final (mouse, _) = await pump(tester);
    MouseCursor? cursor() =>
        RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1);
    expect(cursor(), isNot(SystemMouseCursors.none));
    await tester.pump(PageMouse.hidesAfter + ms(100));
    await tester.pump();
    expect(cursor(), SystemMouseCursors.none);
    await tester.sendEventToBinding(mouse.hover(const Offset(320, 300)));
    await tester.pump();
    await tester.pump();
    expect(cursor(), isNot(SystemMouseCursors.none));
    await tester.pumpWidget(const SizedBox()); // no timer left behind
  });
}
