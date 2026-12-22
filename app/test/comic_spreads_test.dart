import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monterrey/data/api.dart';
import 'package:monterrey/data/models.dart';
import 'package:monterrey/reader/comic_engine.dart';
import 'package:monterrey/reader/page_turns.dart';
import 'package:monterrey/reader/spreads.dart';

/// Fixing spreads by hand (B8.8): tall pages, page 3 a double page unless
/// said otherwise.
void main() {
  Future<ComicEngine> open(
    WidgetTester tester, {
    required Size window,
    WidePages wide = WidePages.whole,
    Set<int>? shifts,
    void Function(Set<int>, WidePages)? saved,
    int pages = 5,
    int wideAt = 2,
    int height = 750,
  }) async {
    tester.view.physicalSize = window;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final png = await tester.runAsync(_page);
    final engine = ComicEngine(
      book: Book({'id': 'w', 'format': 'cbz', 'title': 'Wide'}),
      controls: ValueNotifier(false),
      changed: (_) {},
      preferencesChanged: (_, _) {},
      layout: ComicLayout.auto,
      direction: ComicDirection.ltr,
      streaming: true,
      pageTurn: () => PageTurn.none,
      wide: wide,
      shifts: shifts,
      spreadsChanged: saved,
    );
    await tester.runAsync(
      () => engine.open(
        api: _FakeApi(png!, pages, wideAt, height),
        restart: true,
      ),
    );
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: engine.view())));
    await tester.pump();
    await tester.pump();
    return engine;
  }

  List<(int, WidePart)> shown(WidgetTester tester) => [
    for (final image in tester.widgetList<ComicImage>(
      find.descendant(
        of: find.byType(InteractiveViewer).hitTestable(),
        matching: find.byType(ComicImage),
      ),
    ))
      (image.index, image.part),
  ];

  Future<void> tap(WidgetTester tester, double x) async {
    await tester.tapAt(Offset(x, 300));
    await tester.pump(const Duration(milliseconds: 400));
  }

  testWidgets('a wide page splits into halves in reading order', (
    tester,
  ) async {
    final engine = await open(
      tester,
      window: const Size(400, 600),
      wide: WidePages.split,
    );
    final seen = <(int, WidePart)>[];
    for (var turn = 0; turn < 5; turn++) {
      seen.addAll(shown(tester));
      await tap(tester, 380);
    }
    expect(seen, [
      (0, WidePart.whole),
      (1, WidePart.whole),
      (2, WidePart.left),
      (2, WidePart.right),
      (3, WidePart.whole),
    ]);
    expect(engine.current, 4);
    // Back into it: its second half first.
    await tap(tester, 20);
    await tap(tester, 20);
    expect(shown(tester), [(2, WidePart.right)]);
    expect(engine.current, 2);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('or turns sideways', (tester) async {
    await open(tester, window: const Size(400, 600), wide: WidePages.rotate);
    await tap(tester, 380);
    await tap(tester, 380);
    expect(shown(tester), [(2, WidePart.rotate)]);
    expect(find.byType(RotatedBox), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Shift by one page re-pairs the pages after it, and is kept', (
    tester,
  ) async {
    Set<int>? kept;
    final engine = await open(
      tester,
      window: const Size(1200, 800),
      pages: 7,
      wideAt: -1,
      saved: (shifts, _) => kept = shifts,
    );
    await tap(tester, 1180);
    expect(shown(tester), [(1, WidePart.whole), (2, WidePart.whole)]);
    expect(engine.paired, isTrue);
    engine.toggleShift();
    await tester.pump();
    await tester.pump();
    expect(kept, {1});
    expect(shown(tester), [(1, WidePart.whole)]);
    await tap(tester, 1180);
    expect(shown(tester), [(2, WidePart.whole), (3, WidePart.whole)]);
    // Back on the page shifted at, pressed again, the shift is gone.
    await tap(tester, 20);
    expect(shown(tester), [(1, WidePart.whole)]);
    engine.toggleShift();
    await tester.pump();
    await tester.pump();
    expect(kept, isEmpty, reason: 'pressed again, the shift is gone');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a webtoon scrolls on Auto, in a strip sized to the screen', (
    tester,
  ) async {
    double stripOf(WidgetTester tester) =>
        tester.getSize(find.byType(ComicImage).first).width;
    var engine = await open(
      tester,
      window: const Size(400, 600),
      wideAt: -1,
      height: 2000,
    );
    expect(engine.webtoon, isTrue);
    expect(engine.layout, ComicLayout.auto);
    expect(find.byType(ListView), findsOneWidget);
    expect(find.byType(PageView), findsNothing);
    expect(stripOf(tester), 400, reason: 'a phone: all the width');
    // Pages follow one another with no gap: at the join of the first two.
    await tester.drag(find.byType(ListView), const Offset(0, -1300));
    await tester.pump();
    final first = tester.getRect(find.byType(ComicImage).at(0));
    final second = tester.getRect(find.byType(ComicImage).at(1));
    expect(second.top, first.bottom);
    await tester.pumpWidget(const SizedBox());

    engine = await open(
      tester,
      window: const Size(1200, 800),
      wideAt: -1,
      height: 2000,
    );
    expect(stripOf(tester), 900, reason: 'a tablet sideways starts at 75%');
    engine.setStrip(60);
    await tester.pump();
    expect(stripOf(tester), 720);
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
  _FakeApi(this.png, this.count, this.wideAt, this.height)
    : super(Uri.parse('http://127.0.0.1:9'));
  final int height;
  final Uint8List png;
  final int count;
  final int wideAt;

  @override
  Future<Json> pages(String id) async => {
    'pages': [
      for (var i = 0; i < count; i++)
        {
          'index': i,
          'href': '$i.png',
          'width': i == wideAt ? 1000 : 500,
          'height': height,
          'spread': i == wideAt,
        },
    ],
  };

  @override
  Future<Uint8List> bytes(String path) async => png;
}
