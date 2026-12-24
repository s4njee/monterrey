import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monterrey/data/api.dart';
import 'package:monterrey/data/local_library.dart';
import 'package:monterrey/data/models.dart';
import 'package:monterrey/data/session.dart';
import 'package:monterrey/reader/comic_engine.dart';
import 'package:monterrey/reader/page_turns.dart';
import 'package:monterrey/reader/reader_keys.dart';
import 'package:monterrey/reader/reading_aids.dart';
import 'package:monterrey/theme/paper_theme.dart';

/// The reading ruler and scrolling by itself (B3.11), and pages that fade
/// (B3.12). What happens in an EPUB's own pages is tried in
/// web/e2e/app-aids.mjs.
void main() {
  test('kept on this device, and EPUBs turn at once until chosen', () async {
    HttpOverrides.global = null;
    final local = LocalLibrary(Directory.systemTemp, NativeDatabase.memory());
    final session = Session(local);
    addTearDown(local.close);
    addTearDown(session.dispose);
    expect(session.pageTurn, PageTurn.slide);
    expect(session.epubTurn, PageTurn.none);
    await session.setPageTurn(PageTurn.slide);
    expect(session.epubTurn, PageTurn.slide);
    await session.setPageTurn(PageTurn.fade);
    expect(
      (session.pageTurn, session.epubTurn),
      (PageTurn.fade, PageTurn.fade),
    );
    await session.setRulerLines(3);
    await session.setAutoScroll(true);
    await session.setScrollSpeed(7);
    for (final (key, value) in [
      ('pageTurn', 'fade'),
      ('ruler', '3'),
      ('autoScroll', 'true'),
      ('scrollSpeed', '7'),
    ]) {
      expect(await local.setting(session.account, key), value);
    }
  });

  test('the speeds are the web’s', () {
    expect(ReadingAids.pace(1), 10);
    expect(ReadingAids.pace(ReadingAids.usualSpeed), closeTo(24.6, 0.01));
    expect(ReadingAids.pace(ReadingAids.speeds), closeTo(148.9, 0.1));
  });

  test('up and down move the ruler, and Space starts scrolling', () {
    ReaderCommand? press(LogicalKeyboardKey key, {bool on = true}) =>
        readerCommand(
          key,
          rtl: false,
          focus: KeyFocus.page,
          ruler: on,
          rolls: on,
        );
    expect(press(LogicalKeyboardKey.arrowDown), ReaderCommand.rulerDown);
    expect(press(LogicalKeyboardKey.arrowUp), ReaderCommand.rulerUp);
    expect(press(LogicalKeyboardKey.space), ReaderCommand.roll);
    expect(press(LogicalKeyboardKey.pageDown), ReaderCommand.forward);
    expect(
      press(LogicalKeyboardKey.arrowDown, on: false),
      ReaderCommand.forward,
    );
    expect(press(LogicalKeyboardKey.space, on: false), ReaderCommand.forward);
  });

  testWidgets('asks the page what a tap was for until it knows', (
    tester,
  ) async {
    const pages = MethodChannel('dev.monterrey/pages');
    final answers = ['', '', 'forward', 'none'];
    final asked = <Object?>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(pages, (
      call,
    ) async {
      expect(call.method, 'aid');
      final arguments = call.arguments as Map;
      asked.add(jsonDecode(arguments['ask'] as String));
      expect(arguments['all'], false);
      return answers.removeAt(0);
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        pages,
        null,
      ),
    );
    await tester.runAsync(() async {
      expect(await ReadingAids.tapped(), 'forward');
      expect(await ReadingAids.tapped(), isNull);
    });
    expect(asked, List.filled(4, {'tap': true}));
  });

  testWidgets('a fade covers the page while it turns, and nothing else does', (
    tester,
  ) async {
    late BuildContext inside;
    Future<void> show({required bool on}) => tester.pumpWidget(
      MediaQuery(
        // Reduce Motion: a fade moves nothing.
        data: const MediaQueryData(disableAnimations: true),
        child: Directionality(
          textDirection: TextDirection.ltr,
          child: PageFade(
            on: on,
            color: () => const Color(0xFF112233),
            child: Builder(
              builder: (context) {
                inside = context;
                return const SizedBox();
              },
            ),
          ),
        ),
      ),
    );
    double cover() {
      final found = find.byType(ColoredBox);
      return found.evaluate().isEmpty
          ? 0
          : tester.widget<ColoredBox>(found).color.a;
    }

    await show(on: true);
    var turned = 0;
    Future<void> act() async => turned++;
    final done = PageFade.turn(inside, PageTurn.fade, act);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 45));
    expect(cover(), inExclusiveRange(0.1, 0.9));
    expect(turned, 0);
    // Turning again meanwhile goes at once.
    await PageFade.turn(inside, PageTurn.fade, act);
    expect(turned, 1);
    await tester.pump(const Duration(milliseconds: 60));
    expect((cover(), turned), (1, 2));
    await tester.pump(const Duration(milliseconds: 60));
    await done;
    await tester.pumpAndSettle();
    expect(cover(), 0);

    await PageFade.turn(inside, PageTurn.none, act);
    await PageFade.turn(inside, PageTurn.slide, act);
    await PageFade.turn(null, PageTurn.fade, act);
    await show(on: false); // an e-ink screen
    await PageFade.turn(inside, PageTurn.fade, act);
    expect((cover(), turned), (0, 6));
  });

  testWidgets('scrolls until paused, waits for a finger, and goes on to the '
      'next chapter', (tester) async {
    final paces = <double>[];
    var now = Rolling.on, held = false, chapters = 0, speed = 4;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildPaperTheme(PaperTheme.day),
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, again) => AutoScrollBar(
              speed: speed,
              setSpeed: (value) => again(() => speed = value),
              roll: (pace) async {
                paces.add(pace);
                return now;
              },
              onward: () async => chapters++,
              held: () => held,
              colors: context.colors,
            ),
          ),
        ),
      ),
    );
    const half = Duration(milliseconds: 500);
    await tester.pump(half);
    expect(paces, isEmpty);
    await tester.tap(find.byTooltip('Scroll'));
    await tester.pump(half);
    expect(paces, [ReadingAids.pace(4), ReadingAids.pace(4)]);
    held = true;
    await tester.pump(half);
    expect(paces, hasLength(2));
    held = false;
    await tester.tap(find.byTooltip('Faster'));
    await tester.pump();
    expect(paces.last, ReadingAids.pace(5));
    expect(find.text('5'), findsOneWidget);

    now = Rolling.end;
    await tester.pump(half);
    expect(chapters, 1);
    now = Rolling.on;
    await tester.pump(half);
    now = Rolling.end;
    // The end of the book: it stops.
    for (var i = 0; i < 6; i++) {
      await tester.pump(half);
    }
    expect(chapters, 2);
    expect(paces.last, 0);
    expect(find.byTooltip('Scroll'), findsOneWidget);
  });

  testWidgets('a comic’s strip scrolls by itself to its end', (tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final png = await tester.runAsync(_page);
    final engine = ComicEngine(
      book: Book({'id': 's', 'format': 'cbz', 'title': 'Strip'}),
      controls: ValueNotifier(false),
      changed: (_) {},
      preferencesChanged: (_, _) {},
      layout: ComicLayout.scroll,
      direction: ComicDirection.ltr,
      streaming: true,
      pageTurn: () => PageTurn.none,
    );
    await tester.runAsync(
      () => engine.open(api: _FakeApi(png!), restart: true),
    );
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: engine.view())));
    await tester.pump();
    await tester.pump();
    expect(engine.rolls, isTrue);
    double at() => tester
        .state<ScrollableState>(find.byType(Scrollable).first)
        .position
        .pixels;
    final from = at();
    expect(await engine.roll(100), Rolling.on);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(at() - from, closeTo(100, 5));
    // Asked again, it goes on as it was.
    expect(await engine.roll(100), Rolling.on);
    await tester.pump(const Duration(seconds: 1));
    expect(at() - from, closeTo(200, 10));
    await engine.roll(0);
    await tester.pump(const Duration(seconds: 1));
    expect(at() - from, closeTo(200, 10));
    for (var i = 0; i < 20; i++) {
      if (await engine.roll(1000) == Rolling.end) break;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
    }
    expect(await engine.roll(1000), Rolling.end);
    expect(engine.current, 3);

    await tester.pumpWidget(const SizedBox());
    engine.dispose();
    await tester.pump(const Duration(seconds: 3));
  });
}

Future<Uint8List> _page() async {
  final recorder = ui.PictureRecorder();
  Canvas(recorder).drawColor(const Color(0xFF884422), BlendMode.src);
  final image = await recorder.endRecording().toImage(40, 80);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  return data!.buffer.asUint8List();
}

class _FakeApi extends MonterreyApi {
  _FakeApi(this.png) : super(Uri.parse('http://127.0.0.1:9'));
  final Uint8List png;

  @override
  Future<Json> pages(String id) async => {
    'pages': [
      for (var i = 0; i < 4; i++)
        {'index': i, 'href': '$i.png', 'width': 500, 'height': 1000},
    ],
  };

  @override
  Future<Uint8List> bytes(String path) async => png;
}
