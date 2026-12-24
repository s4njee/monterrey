import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monterrey/data/reading_settings.dart';
import 'package:monterrey/reader/page_taps.dart';
import 'package:monterrey/reader/reader_keys.dart';

/// Takes what's left, as a native page does.
class _Page extends OneSequenceGestureRecognizer {
  _Page(this.given);
  final List<int> given;

  @override
  void handleEvent(PointerEvent event) {
    if (event is PointerUpEvent) stopTrackingPointer(event.pointer);
  }

  @override
  void acceptGesture(int pointer) => given.add(pointer);

  @override
  void didStopTrackingLastPointer(int pointer) {}

  @override
  String get debugDescription => 'page';
}

void main() {
  late List<String> said;
  late List<int> given;

  Future<void> pump(WidgetTester tester) async {
    said = [];
    given = [];
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: PinchSteps(
          started: () => said.add('start'),
          stepped: (larger) => said.add(larger ? 'larger' : 'smaller'),
          ended: () => said.add('end'),
          child: QuickTaps(
            tapped: (at) => said.add('tap ${at.dx.round()}'),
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
      ),
    );
  }

  testWidgets('a pinch steps once, and only the first finger is the page’s', (
    tester,
  ) async {
    await pump(tester);
    final a = await tester.startGesture(const Offset(100, 200), pointer: 1);
    final b = await tester.startGesture(const Offset(200, 200), pointer: 2);
    await b.moveTo(const Offset(215, 200));
    expect(said, ['start']); // too little to mean it
    await b.moveTo(const Offset(260, 200));
    await b.moveTo(const Offset(400, 200));
    expect(said, ['start', 'larger']);
    await a.up();
    expect(said, ['start', 'larger']);
    await b.up();
    expect(said, ['start', 'larger', 'end']);
    expect(given, [1]);

    said.clear();
    final c = await tester.startGesture(const Offset(100, 200), pointer: 3);
    final d = await tester.startGesture(const Offset(300, 200), pointer: 4);
    await c.moveTo(const Offset(180, 200));
    await c.up();
    await d.up();
    expect(said, ['start', 'smaller', 'end']);
  });

  testWidgets('one finger is left alone, and a quick tap is noticed', (
    tester,
  ) async {
    await pump(tester);
    await tester.tapAt(const Offset(50, 60));
    await tester.dragFrom(const Offset(50, 60), const Offset(120, 0));
    await tester.longPressAt(const Offset(50, 60));
    expect(said, ['tap 50']);
    expect(given, hasLength(3));
  });

  group('a tapped drawing', () {
    Future<Drawing?> ask(List<String?> answers) => tappedDrawing(
      () async => answers.isEmpty ? '' : answers.removeAt(0),
      every: Duration.zero,
    );
    test('is asked for until the page has drawn it', () async {
      final drawing = await ask([
        '',
        'wait',
        'wait',
        jsonEncode({
          'caption': 'Figure 2',
          'png': base64Encode([1, 2]),
        }),
      ]);
      expect(drawing!.caption, 'Figure 2');
      expect(drawing.png, [1, 2]);
    });
    test('has no picture when the page couldn’t draw it', () async {
      expect((await ask(['{"caption":""}']))!.png, isNull);
    });
    test('is nothing when the tap was elsewhere', () async {
      final left = <String?>['none', 'wait'];
      expect(await ask(left), isNull);
      expect(left, ['wait']); // not asked again
      expect(await ask([]), isNull);
    });
  });

  test('Ctrl with + and − changes the text size, where there is text', () {
    ReaderCommand? press(
      LogicalKeyboardKey key, {
      bool shift = false,
      bool primary = true,
      bool text = true,
    }) => readerCommand(
      key,
      rtl: false,
      focus: KeyFocus.page,
      shift: shift,
      primary: primary,
      text: text,
    );
    expect(press(LogicalKeyboardKey.equal), ReaderCommand.larger);
    expect(press(LogicalKeyboardKey.equal, shift: true), ReaderCommand.larger);
    expect(press(LogicalKeyboardKey.add), ReaderCommand.larger);
    expect(press(LogicalKeyboardKey.numpadSubtract), ReaderCommand.smaller);
    expect(press(LogicalKeyboardKey.digit0), ReaderCommand.usualSize);
    expect(press(LogicalKeyboardKey.equal, primary: false), isNull);
    expect(press(LogicalKeyboardKey.equal, text: false), isNull);
  });

  test('the usual text size leaves the other choices', () {
    const chosen = ReadingSettings(textSize: 8, lineHeight: 2);
    final usual = chosen.withUsualTextSize();
    expect(usual.chosenTextSize, isNull);
    expect(usual.lineHeight, 2);
  });
}
