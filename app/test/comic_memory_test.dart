import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monterrey/data/api.dart';
import 'package:monterrey/data/models.dart';
import 'package:monterrey/data/reading_settings.dart';
import 'package:monterrey/reader/comic_engine.dart';
import 'package:monterrey/reader/page_turns.dart';

/// Comics within memory (backlog B16.6).
void main() {
  const pages = 600;

  Future<Uint8List> page() async {
    final recorder = ui.PictureRecorder();
    Canvas(recorder).drawColor(Colors.teal, BlendMode.src);
    final image = await recorder.endRecording().toImage(1200, 1800);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    return data!.buffer.asUint8List();
  }

  Future<ComicEngine> open(
    WidgetTester tester,
    _Api api, {
    ComicLayout layout = ComicLayout.single,
    Size size = const Size(400, 600),
    double ratio = 2,
  }) async {
    tester.view.physicalSize = size * ratio;
    tester.view.devicePixelRatio = ratio;
    addTearDown(tester.view.reset);
    imageCache.clear();
    final engine = ComicEngine(
      book: Book({'id': 'long', 'format': 'cbz', 'title': 'Long'}),
      controls: ValueNotifier(false),
      changed: (_) {},
      preferencesChanged: (_, _) {},
      layout: layout,
      direction: ComicDirection.ltr,
      streaming: true,
      pageTurn: () => PageTurn.none,
    );
    await tester.runAsync(() => engine.open(api: api, restart: true));
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: engine.view())));
    return engine;
  }

  /// Lets files and pictures load, which a test's own clock doesn't.
  Future<void> settle(WidgetTester tester, [int times = 3]) async {
    for (var i = 0; i < times; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  /// The pixels of the page on the screen, or null if it's blank.
  Size? shown(WidgetTester tester, int index) {
    for (final raw in tester.widgetList<RawImage>(
      find.descendant(
        of: find.byWidgetPredicate((w) => w is ComicImage && w.index == index),
        matching: find.byType(RawImage),
      ),
    )) {
      final image = raw.image;
      if (image != null) {
        return Size(image.width.toDouble(), image.height.toDouble());
      }
    }
    return null;
  }

  testWidgets('a 600-page volume keeps memory flat with no blank pages', (
    tester,
  ) async {
    final api = _Api((await tester.runAsync(page))!, pages);
    final engine = await open(tester, api);
    await settle(tester, 8);
    var most = 0;
    for (var n = 0; n < pages - 1; n++) {
      await engine.turn(true);
      await tester.pump();
      expect(shown(tester, n + 1), isNotNull, reason: 'page ${n + 2} is blank');
      await settle(tester, 1);
      most = most > imageCache.currentSizeBytes
          ? most
          : imageCache.currentSizeBytes;
    }
    expect(engine.current, pages - 1);
    // Four pages of 800 by 1200, and no more, however long the book.
    expect(most, lessThanOrEqualTo(4 * 800 * 1200 * 4));
    expect(api.asked, hasLength(pages), reason: 'each page is read once');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('pages are decoded at the width the screen needs, sharper when '
      'zoomed', (tester) async {
    final api = _Api((await tester.runAsync(page))!, 20);
    final engine = await open(tester, api);
    await settle(tester, 8);
    expect(shown(tester, 0), const Size(800, 1200));
    expect(engine.decodedPages, (0, 2));
    // Double tap: twice the size, so the file's own 1200 pixels.
    await tester.tapAt(const Offset(200, 300));
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tapAt(const Offset(200, 300));
    await tester.pump();
    expect(shown(tester, 0), isNotNull, reason: 'it stays while it sharpens');
    await settle(tester, 8);
    expect(shown(tester, 0), const Size(1200, 1800));

    // Half the screen each in a spread, two pages ahead and a spread behind.
    final pairs = await open(
      tester,
      api,
      layout: ComicLayout.spread,
      size: const Size(1000, 700),
      ratio: 1,
    );
    await settle(tester, 8);
    await tester.runAsync(() => pairs.seek(6));
    await tester.pump();
    await settle(tester, 8);
    expect(pairs.shownPages, hasLength(2));
    final first = pairs.shownPages.first - 1;
    expect(pairs.decodedPages, (first - 2, first + 3));
    expect(shown(tester, first)!.width, 480);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('short of memory, only the page shown stays and the rest comes '
      'back', (tester) async {
    final api = _Api((await tester.runAsync(page))!, 20);
    final engine = await open(tester, api);
    await settle(tester, 8);
    expect(engine.loaded(1), isNotNull);
    engine.freeMemory();
    expect(engine.loaded(0), isNotNull);
    expect(engine.loaded(1), isNull);
    expect(shown(tester, 0), isNotNull);
    await engine.turn(true);
    await settle(tester, 8);
    expect(shown(tester, 1), isNotNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a wide page cut in half is decoded for its whole width', (
    tester,
  ) async {
    final api = _Api((await tester.runAsync(page))!, 3, width: 2400);
    final engine = await open(tester, api);
    engine.setWide(WidePages.split);
    await tester.pump();
    // Each half fills the screen's 800 pixels.
    expect(engine.decodeWidth(0), 1600);
    engine.setFit(ComicFit.height);
    await tester.pump();
    expect(engine.decodeWidth(0), 1600);
    await tester.pumpWidget(const SizedBox());
  });
}

class _Api extends MonterreyApi {
  _Api(this.png, this.count, {this.width = 1200})
    : super(Uri.parse('http://127.0.0.1:9'));
  final Uint8List png;
  final int count;
  final int width;
  final asked = <String>[];

  @override
  Future<Json> pages(String id) async => {
    'pages': [
      for (var i = 0; i < count; i++)
        {
          'index': i,
          'href': '$i.png',
          'width': width,
          'height': 1800,
          'spread': width > 1800,
        },
    ],
  };

  @override
  Future<Uint8List> bytes(String path) async {
    asked.add(path);
    return Uint8List.fromList(png); // each page's bytes are its own
  }
}
