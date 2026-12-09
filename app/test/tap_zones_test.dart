import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monterrey/reader/tap_zones.dart';
import 'package:monterrey/theme/paper_theme.dart';

Widget _sized(Widget child, {double width = 760, bool still = false}) =>
    MaterialApp(
      theme: buildPaperTheme(PaperTheme.day),
      home: MediaQuery(
        data: MediaQueryData(size: Size(width, 700), disableAnimations: still),
        child: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(width: width, height: 700, child: child),
        ),
      ),
    );

void main() {
  group('tapZone', () {
    test('the outer 30% turns, the middle shows the controls', () {
      expect(tapEdge(1000), 300);
      expect(tapZone(0, 1000, rtl: false), TapZone.back);
      expect(tapZone(299, 1000, rtl: false), TapZone.back);
      expect(tapZone(300, 1000, rtl: false), TapZone.controls);
      expect(tapZone(699, 1000, rtl: false), TapZone.controls);
      expect(tapZone(700, 1000, rtl: false), TapZone.forward);
      expect(tapZone(999, 1000, rtl: false), TapZone.forward);
    });

    test('right to left turns forward on the left', () {
      expect(tapZone(10, 1000, rtl: true), TapZone.forward);
      expect(tapZone(500, 1000, rtl: true), TapZone.controls);
      expect(tapZone(990, 1000, rtl: true), TapZone.back);
    });

    test('a side is at least 80 points, and at most half', () {
      expect(tapEdge(200), 80);
      expect(tapZone(79, 200, rtl: false), TapZone.back);
      expect(tapZone(100, 200, rtl: false), TapZone.controls);
      expect(tapZone(121, 200, rtl: false), TapZone.forward);
      expect(tapEdge(100), 50);
      expect(tapZone(49, 100, rtl: false), TapZone.back);
      expect(tapZone(50, 100, rtl: false), TapZone.forward);
    });

    test('a tablet in landscape and portrait', () {
      // 13-inch iPad: 1366 by 1024 points.
      expect(tapEdge(1366), closeTo(409.8, 0.01));
      expect(tapEdge(1024), closeTo(307.2, 0.01));
    });
  });

  group('PageMargins', () {
    Future<List<String>> tapAt(
      WidgetTester tester,
      List<double> xs, {
      bool rtl = false,
      bool paged = true,
    }) async {
      final calls = <String>[];
      await tester.pumpWidget(
        _sized(
          PageMargins(
            rtl: rtl,
            paged: paged,
            turn: (forward) => calls.add(forward ? 'forward' : 'back'),
            toggleControls: () => calls.add('controls'),
          ),
        ),
      );
      for (final x in xs) {
        await tester.tapAt(Offset(x, 300));
        await tester.pump(const Duration(milliseconds: 400));
      }
      return calls;
    }

    testWidgets('taps follow the zones over the whole width', (tester) async {
      expect(await tapAt(tester, [40, 380, 720]), [
        'back',
        'controls',
        'forward',
      ]);
    });

    testWidgets('right to left swaps the sides', (tester) async {
      expect(await tapAt(tester, [40, 720], rtl: true), ['forward', 'back']);
    });

    testWidgets('scrolling: every tap shows the controls', (tester) async {
      expect(await tapAt(tester, [40, 380, 720], paged: false), [
        'controls',
        'controls',
        'controls',
      ]);
    });

    testWidgets('a swipe towards the start of the line turns forward', (
      tester,
    ) async {
      final calls = <String>[];
      await tester.pumpWidget(
        _sized(
          PageMargins(
            rtl: false,
            paged: true,
            turn: (forward) => calls.add(forward ? 'forward' : 'back'),
            toggleControls: () => calls.add('controls'),
          ),
        ),
      );
      await tester.flingFrom(
        const Offset(600, 300),
        const Offset(-300, 0),
        1000,
      );
      await tester.pumpAndSettle();
      await tester.flingFrom(
        const Offset(400, 300),
        const Offset(300, 0),
        1000,
      );
      await tester.pumpAndSettle();
      expect(calls, ['forward', 'back']);
    });
  });

  group('TapTurns', () {
    Future<List<bool>> pumpTurns(WidgetTester tester) async {
      final turns = <bool>[];
      await tester.pumpWidget(
        _sized(
          TapTurns(
            rtl: false,
            turn: turns.add,
            child: const ColoredBox(color: Color(0xffffffff)),
          ),
        ),
      );
      return turns;
    }

    testWidgets('a tap at a side turns; the middle does nothing', (
      tester,
    ) async {
      final turns = await pumpTurns(tester);
      await tester.tapAt(const Offset(40, 300));
      await tester.tapAt(const Offset(380, 300));
      await tester.tapAt(const Offset(720, 300));
      expect(turns, [false, true]);
    });

    testWidgets('a drag, a long press or a pinch is not a tap', (tester) async {
      final turns = await pumpTurns(tester);
      await tester.dragFrom(const Offset(720, 300), const Offset(0, 120));

      final press = await tester.startGesture(const Offset(720, 300));
      await tester.pump(const Duration(milliseconds: 800));
      await press.up();

      final first = await tester.startGesture(const Offset(720, 300));
      final second = await tester.startGesture(const Offset(680, 300));
      await second.up();
      await first.up();
      expect(turns, isEmpty);
    });
  });

  group('TapZonesHint', () {
    testWidgets('names the zones, and a tap closes it', (tester) async {
      var closed = false;
      await tester.pumpWidget(
        _sized(TapZonesHint(rtl: false, closed: () => closed = true)),
      );
      await tester.pump();
      final previous = tester.getCenter(find.text('Previous page'));
      final next = tester.getCenter(find.text('Next page'));
      expect(previous.dx, lessThan(228));
      expect(next.dx, greaterThan(532));
      expect(find.text('Show or hide the controls'), findsOneWidget);

      await tester.tap(find.text('Show or hide the controls'));
      await tester.pumpAndSettle();
      expect(closed, isTrue);
    });

    testWidgets('closes by itself', (tester) async {
      var closed = false;
      await tester.pumpWidget(
        _sized(TapZonesHint(rtl: true, closed: () => closed = true)),
      );
      await tester.pump();
      // Right to left: forward is on the left.
      expect(tester.getCenter(find.text('Next page')).dx, lessThan(228));
      await tester.pump(TapZonesHint.shownFor);
      await tester.pumpAndSettle();
      expect(closed, isTrue);
    });

    testWidgets('Reduce Motion closes it at once', (tester) async {
      var closed = false;
      await tester.pumpWidget(
        _sized(
          TapZonesHint(rtl: false, closed: () => closed = true),
          still: true,
        ),
      );
      await tester.pump();
      await tester.tap(find.text('Next page'));
      await tester.pump();
      expect(closed, isTrue);
    });
  });
}
