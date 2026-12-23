import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monterrey/reader/pencil.dart';

/// Takes what's left, as a native page does: every touch nobody else wants.
class _Page extends OneSequenceGestureRecognizer {
  _Page(this.given);
  final List<PointerDeviceKind> given;
  PointerDeviceKind _kind = PointerDeviceKind.touch;

  @override
  void addAllowedPointer(PointerDownEvent event) {
    super.addAllowedPointer(event);
    _kind = event.kind;
  }

  @override
  void handleEvent(PointerEvent event) {
    if (event is PointerUpEvent) stopTrackingPointer(event.pointer);
  }

  @override
  void acceptGesture(int pointer) => given.add(_kind);

  @override
  void didStopTrackingLastPointer(int pointer) {}

  @override
  String get debugDescription => 'page';
}

void main() {
  late List<(PencilStep, Offset)> told;
  late List<PointerDeviceKind> given;
  var onText = true;

  Future<void> pump(WidgetTester tester) async {
    told = [];
    given = [];
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: PencilDrags(
          told: (step, at) async {
            told.add((step, at));
            return onText;
          },
          child: RawGestureDetector(
            behavior: HitTestBehavior.opaque,
            gestures: {
              _Page: GestureRecognizerFactoryWithHandlers<_Page>(
                () => _Page(given),
                (_) {},
              ),
            },
            child: const SizedBox.expand(),
          ),
        ),
      ),
    );
  }

  Future<void> drag(WidgetTester tester, PointerDeviceKind kind) async {
    final touch = await tester.startGesture(const Offset(100, 100), kind: kind);
    await tester.pump();
    for (var x = 110.0; x <= 200; x += 30) {
      await touch.moveTo(Offset(x, 102));
      await tester.pump();
    }
    await touch.up();
    await tester.pump();
  }

  setUp(() => onText = true);

  testWidgets('a pencil’s drag is told to the page from where it came down', (
    tester,
  ) async {
    await pump(tester);
    await drag(tester, PointerDeviceKind.stylus);
    expect(told.first, (PencilStep.start, const Offset(100, 100)));
    expect(told.where((t) => t.$1 == PencilStep.move), isNotEmpty);
    expect(told.last, (PencilStep.end, const Offset(200, 102)));
    expect(given, isEmpty);
    // And again.
    told.clear();
    await drag(tester, PointerDeviceKind.stylus);
    expect(told.map((t) => t.$1), contains(PencilStep.end));
  });

  testWidgets('a finger’s drag is the page’s', (tester) async {
    await pump(tester);
    await drag(tester, PointerDeviceKind.touch);
    expect(told, isEmpty);
    expect(given, [PointerDeviceKind.touch]);
  });

  testWidgets('a pencil’s tap and long press are the page’s', (tester) async {
    await pump(tester);
    await tester.tapAt(const Offset(50, 50), kind: PointerDeviceKind.stylus);
    await tester.pump();
    expect(given, hasLength(1));
    final held = await tester.startGesture(
      const Offset(50, 50),
      kind: PointerDeviceKind.stylus,
    );
    await tester.pump(const Duration(milliseconds: 350));
    expect(given, hasLength(2), reason: 'before it is lifted');
    await held.moveBy(const Offset(60, 0));
    await held.up();
    await tester.pump();
    expect(told, isEmpty);
  });

  testWidgets('a drag that starts beside the text says no more', (
    tester,
  ) async {
    onText = false;
    await pump(tester);
    await drag(tester, PointerDeviceKind.stylus);
    expect(told.map((t) => t.$1), [PencilStep.start]);
  });
}
