import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart' show kLongPressTimeout;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monterrey/data/api.dart';
import 'package:monterrey/data/models.dart';
import 'package:monterrey/reader/comic_engine.dart';
import 'package:monterrey/reader/page_look.dart';

/// Brightness, contrast, sharpness and greyscale, per comic (B8.10).
void main() {
  List<double> apply(List<double> m, List<double> rgb) => [
    for (var row = 0; row < 3; row++)
      m[row * 5] * rgb[0] +
          m[row * 5 + 1] * rgb[1] +
          m[row * 5 + 2] * rgb[2] +
          m[row * 5 + 4],
  ];

  test('kept as text, and kept in range', () {
    const look = PageLook(
      brightness: 20,
      contrast: -10,
      sharpness: 2,
      greyscale: true,
    );
    expect(PageLook.parse(look.saved()), look);
    expect(
      PageLook.parse('90,-90,7,1'),
      const PageLook(
        brightness: 50,
        contrast: -50,
        sharpness: 3,
        greyscale: true,
      ),
    );
    expect(PageLook.parse('nonsense'), PageLook.plain);
    expect(PageLook.parse(null).isPlain, isTrue);
  });

  test('colours change as CSS brightness, contrast and grayscale do', () {
    expect(PageLook.plain.colorMatrix, isNull);
    expect(
      apply(const PageLook(brightness: 20).colorMatrix!, [100, 100, 100]),
      everyElement(closeTo(120, 0.01)),
    );
    expect(
      apply(const PageLook(contrast: 30).colorMatrix!, [200, 200, 200]),
      everyElement(closeTo(221.75, 0.01)),
    );
    expect(
      apply(const PageLook(greyscale: true).colorMatrix!, [255, 0, 0]),
      everyElement(closeTo(54.21, 0.01)),
    );
    // Brightness first, then contrast, as the web's filter list.
    expect(
      apply(const PageLook(brightness: 20, contrast: 30).colorMatrix!, [
        100,
        100,
        100,
      ]),
      everyElement(closeTo((120 - 127.5) * 1.3 + 127.5, 0.01)),
    );
  });

  test('sharpening lifts a detail from its surroundings, and leaves flat '
      'areas and the outer pixels alone', () {
    Uint8List pixels(int Function(int x, int y) value) => Uint8List.fromList([
      for (var y = 0; y < 5; y++)
        for (var x = 0; x < 5; x++) ...[
          value(x, y),
          value(x, y),
          value(x, y),
          255,
        ],
    ]);
    final flat = pixels((_, _) => 120);
    expect(sharpen(flat, 5, 5, 3), flat);
    final dot = pixels((x, y) => x == 2 && y == 2 ? 160 : 120);
    final sharp = sharpen(dot, 5, 5, 2);
    int at(int x, int y) => sharp[(y * 5 + x) * 4];
    expect(at(2, 2), 160 + 4 * 0.5 * 40);
    expect(at(1, 2), 120 - 0.5 * 40);
    expect(at(0, 2), 120);
    expect(sharp[(2 * 5 + 2) * 4 + 3], 255);
    expect(sharpen(dot, 5, 5, 0), dot);
  });

  testWidgets('a comic draws its pages through the chosen look', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(400, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final png = await tester.runAsync(() async {
      final recorder = ui.PictureRecorder();
      Canvas(recorder).drawRect(
        const Rect.fromLTWH(0, 0, 40, 60),
        Paint()..color = const Color(0xff336699),
      );
      final image = await recorder.endRecording().toImage(40, 60);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      return data!.buffer.asUint8List();
    });
    PageLook? saved;
    final engine = ComicEngine(
      book: Book({'id': 'l', 'format': 'cbz', 'title': 'Looks'}),
      controls: ValueNotifier(false),
      changed: (_) {},
      preferencesChanged: (_, _) {},
      layout: ComicLayout.single,
      direction: ComicDirection.ltr,
      streaming: true,
      look: const PageLook(greyscale: true),
      lookChanged: (look) => saved = look,
    );
    await tester.runAsync(() => engine.open(api: _Api(png!), restart: true));
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: engine.view())));
    for (var i = 0; i < 4; i++) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump();
    }
    expect(find.byType(ColorFiltered), findsWidgets);

    engine.setLook(const PageLook(greyscale: true, sharpness: 2));
    expect(saved?.sharpness, 2);
    final provider = await tester.runAsync(() => engine.image(0));
    expect(provider, isA<SharpenedImage>());
    final info = await tester.runAsync(() async {
      final stream = provider!.resolve(ImageConfiguration.empty);
      final done = Completer<ImageInfo>();
      stream.addListener(
        ImageStreamListener(
          (info, _) => done.complete(info),
          onError: done.completeError,
        ),
      );
      return done.future;
    });
    expect((info!.image.width, info.image.height), (40, 60));

    engine.setLook(PageLook.plain);
    await tester.pump();
    for (var i = 0; i < 4; i++) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump();
    }
    expect(find.byType(ColorFiltered), findsNothing);
    expect(saved, PageLook.plain);

    // Press and hold for the magnifier; it follows the finger, sitting above
    // it, and goes when the finger lifts. The page stays where it was.
    final page = engine.current;
    final finger = await tester.startGesture(const Offset(200, 400));
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
    final loupe = find.byKey(const ValueKey('comic-magnifier'));
    expect(loupe, findsOneWidget);
    await finger.moveBy(const Offset(-60, 30));
    await tester.pump();
    expect(tester.getCenter(loupe), const Offset(140, 430 - 135));
    expect(
      tester.widget<RawMagnifier>(loupe).focalPointOffset,
      const Offset(0, 135),
    );
    await finger.up();
    await tester.pump();
    expect(loupe, findsNothing);
    expect(engine.current, page);
  });
}

class _Api extends MonterreyApi {
  _Api(this.png) : super(Uri.parse('http://127.0.0.1:9'));
  final Uint8List png;

  @override
  Future<Json> pages(String id) async => {
    'pages': [
      for (var i = 0; i < 3; i++)
        {'index': i, 'href': '$i.png', 'width': 40, 'height': 60},
    ],
  };

  @override
  Future<Uint8List> bytes(String path) async => png;
}
