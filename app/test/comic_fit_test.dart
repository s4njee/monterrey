import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monterrey/data/api.dart';
import 'package:monterrey/data/models.dart';
import 'package:monterrey/reader/comic_engine.dart';
import 'package:monterrey/reader/comic_fit.dart';
import 'package:monterrey/reader/page_turns.dart';

void main() {
  // The same fits as the web's comicWidth (B8.1).
  group('fittedSize', () {
    const view = Size(400, 600);
    test('fits a tall page, two pages side by side, and the original', () {
      expect(fittedSize(ComicFit.page, view, [0.5]), const Size(300, 600));
      expect(fittedSize(ComicFit.width, view, [0.5]), const Size(400, 800));
      expect(fittedSize(ComicFit.height, view, [1.5]), const Size(900, 600));
      // Two pages fit their pair: half as tall to fit the width.
      expect(fittedSize(ComicFit.page, view, [0.5, 0.5]), const Size(400, 400));
      expect(
        fittedSize(ComicFit.original, view, [0.5], natural: 1000),
        const Size(500, 1000),
      );
    });
  });

  group('PageScroll', () {
    const scroll = PageScroll(Size(400, 600), Size(800, 1200), 1);
    test('reading begins at the top corner on the comic\'s side', () {
      expect(scroll.start(rtl: false), Offset.zero);
      expect(scroll.start(rtl: true), const Offset(-400, 0));
      expect(scroll.end(rtl: false), const Offset(-400, -600));
    });
    test('moves across a row, then down to the next row\'s start', () {
      var at = scroll.start(rtl: false);
      final seen = <Offset>[at];
      for (var next = scroll.next(at, rtl: false); next != null;) {
        seen.add(at = next);
        next = scroll.next(at, rtl: false);
      }
      expect(seen, const [
        Offset(0, 0),
        Offset(-360, 0),
        Offset(-400, 0),
        Offset(0, -540),
        Offset(-360, -540),
        Offset(-400, -540),
        Offset(0, -600),
        Offset(-360, -600),
        Offset(-400, -600),
      ]);
      // And back, the same way.
      expect(
        scroll.previous(const Offset(0, -600), rtl: false),
        const Offset(-400, -60),
      );
      expect(scroll.previous(Offset.zero, rtl: false), isNull);
    });
    test('right to left reads from the right', () {
      final next = scroll.next(scroll.start(rtl: true), rtl: true);
      expect(next, const Offset(-40, 0));
      expect(
        scroll.next(const Offset(0, 0), rtl: true),
        const Offset(-400, -540),
      );
    });
    test('a page that fits doesn\'t pan', () {
      const fits = PageScroll(Size(400, 600), Size(400, 600), 1);
      expect(fits.overflows, isFalse);
      expect(fits.next(Offset.zero, rtl: false), isNull);
      expect(
        const PageScroll(Size(400, 600), Size(400, 600), 2).overflows,
        isTrue,
      );
    });
  });

  testWidgets('Fit width scrolls down a page, then turns', (tester) async {
    tester.view.physicalSize = const Size(400, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final png = await tester.runAsync(_page);
    final engine = ComicEngine(
      book: Book({'id': 'c', 'format': 'cbz', 'title': 'Tall'}),
      controls: ValueNotifier(false),
      changed: (_) {},
      preferencesChanged: (_, _) {},
      layout: ComicLayout.single,
      direction: ComicDirection.ltr,
      streaming: true,
      pageTurn: () => PageTurn.none,
      fit: ComicFit.width,
    );
    await tester.runAsync(
      () => engine.open(api: _FakeApi(png!), restart: true),
    );
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: engine.view())));
    await tester.pump();
    await tester.pump();

    Matrix4 transform() => tester
        .widget<InteractiveViewer>(find.byType(InteractiveViewer).first)
        .transformationController!
        .value;
    double y() => transform().getTranslation().y;
    Future<void> forward() async {
      await tester.tapAt(const Offset(380, 300));
      await tester.pump(const Duration(milliseconds: 400));
    }

    // 400 wide, so the 1:2 page is 800 tall: two taps reach its foot.
    expect(engine.current, 0);
    expect(y(), 0);
    await forward();
    expect(engine.current, 0);
    expect(y(), -200);
    await forward();
    expect(engine.current, 1, reason: 'the page turns at its foot');
    expect(y(), 0, reason: 'the next page starts at the top');
    // Back: the page before opens at its foot.
    await tester.tapAt(const Offset(20, 300));
    await tester.pump(const Duration(milliseconds: 400));
    expect(engine.current, 0);
    expect(y(), -200);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Fit height on a wide page starts where a manga begins, and a '
      'swipe from the edge turns', (tester) async {
    tester.view.physicalSize = const Size(400, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final png = await tester.runAsync(_page);
    final engine = ComicEngine(
      book: Book({'id': 'm', 'format': 'cbz', 'title': 'Wide'}),
      controls: ValueNotifier(false),
      changed: (_) {},
      preferencesChanged: (_, _) {},
      layout: ComicLayout.single,
      direction: ComicDirection.rtl,
      streaming: true,
      pageTurn: () => PageTurn.none,
      fit: ComicFit.height,
    );
    await tester.runAsync(
      () => engine.open(
        api: _FakeApi(png!, width: 1000, height: 500),
        restart: true,
      ),
    );
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: engine.view())));
    await tester.pump();
    await tester.pump();
    // The pages are decoded, which a test's own clock doesn't wait for.
    for (var i = 0; i < 4; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    double x() => tester
        .widget<InteractiveViewer>(find.byType(InteractiveViewer).first)
        .transformationController!
        .value
        .getTranslation()
        .x;

    // 600 tall, so the 2:1 page is 1200 wide; right to left begins at its
    // right edge, and a tap on the left moves on leftwards.
    expect(x(), -800);
    await tester.tapAt(const Offset(20, 300));
    await tester.pump(const Duration(milliseconds: 400));
    expect(engine.current, 0);
    expect(x(), -440);
    // A swipe towards the start doesn't turn back from the middle of a page.
    await tester.flingFrom(const Offset(200, 300), const Offset(-150, 0), 2000);
    await tester.pumpAndSettle();
    expect(engine.current, 0);
    // From the left edge, a swipe on (rightwards, in RTL) turns the page.
    expect(x(), lessThan(-440), reason: 'the swipe panned instead');
    for (var taps = 0; x() < 0 && taps < 4; taps++) {
      await tester.tapAt(const Offset(20, 300));
      await tester.pump(const Duration(milliseconds: 400));
    }
    expect(engine.current, 0);
    expect(x(), 0);
    await tester.flingFrom(const Offset(100, 300), const Offset(200, 0), 2000);
    await tester.pumpAndSettle();
    expect(engine.current, 1);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a pinch zooms both pages of a spread', (tester) async {
    tester.view.physicalSize = const Size(1000, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final png = await tester.runAsync(_page);
    final engine = ComicEngine(
      book: Book({'id': 's', 'format': 'cbz', 'title': 'Pairs'}),
      controls: ValueNotifier(false),
      changed: (_) {},
      preferencesChanged: (_, _) {},
      layout: ComicLayout.spread,
      direction: ComicDirection.ltr,
      streaming: true,
      pageTurn: () => PageTurn.none,
    );
    await tester.runAsync(
      () => engine.open(api: _FakeApi(png!), restart: true),
    );
    await tester.runAsync(() => engine.seek(2));
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: engine.view())));
    await tester.pump();
    await tester.pump();
    // Pages 2 and 3 share one zoomable view.
    final viewer = find.byType(InteractiveViewer);
    expect(viewer, findsOneWidget);
    expect(
      find.descendant(of: viewer, matching: find.byType(ComicImage)),
      findsNWidgets(2),
    );
    await tester.pumpWidget(const SizedBox());
  });
}

Future<Uint8List> _page() async {
  final recorder = ui.PictureRecorder();
  Canvas(recorder).drawRect(
    const Rect.fromLTWH(0, 0, 10, 20),
    Paint()..color = const Color(0xFF336699),
  );
  final image = await recorder.endRecording().toImage(10, 20);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  return data!.buffer.asUint8List();
}

class _FakeApi extends MonterreyApi {
  _FakeApi(this.png, {this.width = 500, this.height = 1000})
    : super(Uri.parse('http://127.0.0.1:9'));
  final Uint8List png;
  final int width;
  final int height;

  @override
  Future<Json> pages(String id) async => {
    'pages': [
      for (var i = 0; i < 3; i++)
        {'index': i, 'href': '$i.png', 'width': width, 'height': height},
    ],
  };

  @override
  Future<Uint8List> bytes(String path) async => png;
}
