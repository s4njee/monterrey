import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monterrey/data/api.dart';
import 'package:monterrey/data/models.dart';
import 'package:monterrey/reader/comic_engine.dart';
import 'package:monterrey/reader/page_turns.dart';

/// Panel by panel (B8.11): a 2×2 page, then a splash page.
void main() {
  Future<Uint8List> draw(List<Rect> rects) async {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder)
      ..drawRect(
        const Rect.fromLTWH(0, 0, 400, 600),
        Paint()..color = const Color(0xffffffff),
      );
    for (final rect in rects) {
      canvas.drawRect(rect, Paint()..color = const Color(0xff336699));
    }
    final image = await recorder.endRecording().toImage(400, 600);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    return data!.buffer.asUint8List();
  }

  testWidgets('each tap fills the view with the next panel, then turns; a '
      'page without panels shows whole', (tester) async {
    tester.view.physicalSize = const Size(400, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final grid = await tester.runAsync(
      () => draw(const [
        Rect.fromLTRB(20, 20, 195, 290),
        Rect.fromLTRB(205, 20, 380, 290),
        Rect.fromLTRB(20, 310, 195, 580),
        Rect.fromLTRB(205, 310, 380, 580),
      ]),
    );
    final splash = await tester.runAsync(
      () => draw(const [Rect.fromLTRB(10, 10, 390, 590)]),
    );
    bool? saved;
    final engine = ComicEngine(
      book: Book({'id': 'p', 'format': 'cbz', 'title': 'Panels'}),
      controls: ValueNotifier(false),
      changed: (_) {},
      preferencesChanged: (_, _) {},
      layout: ComicLayout.single,
      direction: ComicDirection.ltr,
      streaming: true,
      pageTurn: () => PageTurn.none,
      panelMode: true,
      panelModeChanged: (on) => saved = on,
    );
    await tester.runAsync(
      () => engine.open(api: _Api(grid!, splash!), restart: true),
    );
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: engine.view())));
    Future<void> settle() async {
      for (var i = 0; i < 6; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    (double, double, double) view() {
      final m = tester
          .widget<InteractiveViewer>(find.byType(InteractiveViewer).first)
          .transformationController!
          .value;
      final t = m.getTranslation();
      return (
        double.parse(m.getMaxScaleOnAxis().toStringAsFixed(2)),
        t.x.roundToDouble(),
        t.y.roundToDouble(),
      );
    }

    Future<void> tap(bool forward) async {
      await tester.tapAt(Offset(forward ? 380 : 20, 300));
      await settle();
    }

    await settle();
    // 175 × 270 panels, 2.22 times larger to fill the 400 × 600 view.
    expect(engine.panels.value[0], hasLength(4));
    expect(view(), (2.22, -39, -44), reason: 'the first panel, top left');
    await tap(true);
    expect((engine.current, view()), (0, (2.22, -450, -44)));
    await tap(true);
    await tap(true);
    expect((engine.current, view()), (0, (2.22, -450, -689)));
    await tap(true);
    expect(engine.current, 1, reason: 'the page turns after its last panel');
    expect(engine.panels.value[1], isEmpty);
    expect(view(), (1.0, 0, 0), reason: 'a splash page shows whole');
    // Back: the page before opens at its last panel.
    await tap(false);
    expect((engine.current, view()), (0, (2.22, -450, -689)));

    engine.setPanelMode(false);
    expect(saved, isFalse);
    await settle();
    expect(view(), (1.0, 0, 0));
    await tester.pumpWidget(const SizedBox());
  });
}

class _Api extends MonterreyApi {
  _Api(this.grid, this.splash) : super(Uri.parse('http://127.0.0.1:9'));
  final Uint8List grid;
  final Uint8List splash;

  @override
  Future<Json> pages(String id) async => {
    'pages': [
      for (var i = 0; i < 3; i++)
        {'index': i, 'href': '$i.png', 'width': 400, 'height': 600},
    ],
  };

  @override
  Future<Uint8List> bytes(String path) async =>
      path.contains('/pages/0') ? grid : splash;
}
