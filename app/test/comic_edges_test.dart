import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monterrey/reader/comic_edges.dart';

/// A page of [w]×[h] pixels: [fill] everywhere, [art] inside its box.
Uint8List page(
  int w,
  int h,
  int fill, {
  ({int x, int y, int w, int h, int value})? art,
}) {
  final data = Uint8List(w * h * 4);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final inside =
          art != null &&
          x >= art.x &&
          x < art.x + art.w &&
          y >= art.y &&
          y < art.y + art.h;
      final v = inside ? art.value : fill;
      data.setAll((y * w + x) * 4, [v, v, v, 255]);
    }
  }
  return data;
}

void main() {
  // The same cases as web/src/reader/comicEdges.test.ts (B8.7).
  test('a white border is found, keeping a pixel of it', () {
    final edges = pageEdges(
      page(100, 150, 255, art: (x: 10, y: 15, w: 80, h: 120, value: 90)),
      100,
      150,
    );
    expect(edges.color, const Color(0xFFFFFFFF));
    expect(edges.crop.left, closeTo(0.09, 1e-9));
    expect(edges.crop.top, closeTo(14 / 150, 1e-9));
    expect(edges.crop.right, closeTo(0.91, 1e-9));
    expect(edges.trimmedAspectRatio, closeTo((100 * 0.82) / (150 - 28), 1e-9));
  });

  test('a black border is found where art runs to the other edges', () {
    final edges = pageEdges(
      page(100, 100, 0, art: (x: 5, y: 0, w: 90, h: 100, value: 160)),
      100,
      100,
    );
    expect(edges.crop.left, closeTo(0.04, 1e-9));
    expect(edges.crop.right, closeTo(0.96, 1e-9));
    expect([edges.crop.top, edges.crop.bottom], [0, 1]);
  });

  test('art to the edge, a sky, a blank page and dust', () {
    expect(pageEdges(page(60, 90, 120), 60, 90).trims, isFalse);
    final sky = pageEdges(
      page(100, 100, 255, art: (x: 0, y: 60, w: 100, h: 40, value: 30)),
      100,
      100,
    );
    expect(sky.crop.top, closeTo(0.19, 1e-9));
    expect(pageEdges(page(40, 40, 255), 40, 40).trims, isFalse);
    final dusty = page(
      100,
      100,
      255,
      art: (x: 10, y: 10, w: 80, h: 80, value: 50),
    );
    dusty.setAll((2 * 100 + 50) * 4, [0, 0, 0, 255]);
    expect(pageEdges(dusty, 100, 100).crop.top, closeTo(0.09, 1e-9));
  });

  test('backgrounds follow the choice, or the reading theme', () {
    const paper = Color(0xFFF5EEE1);
    const edge = Color(0xFF123456);
    expect(
      comicBackgroundColor(ComicBackground.black, edge: edge, paper: paper),
      const Color(0xFF000000),
    );
    expect(
      comicBackgroundColor(ComicBackground.edge, edge: edge, paper: paper),
      edge,
    );
    expect(
      comicBackgroundColor(ComicBackground.theme, edge: edge, paper: paper),
      isNull,
    );
    expect(ComicBackground.saved('paper'), ComicBackground.paper);
    expect(ComicBackground.saved(null), ComicBackground.theme);
  });

  testWidgets('a trimmed page shows only its crop', (tester) async {
    const crop = (left: 0.1, top: 0.1, right: 0.9, bottom: 0.9);
    await tester.pumpWidget(
      const Center(
        child: SizedBox(
          width: 400,
          height: 600,
          child: Center(
            child: CroppedPage(
              crop: crop,
              aspectRatio: 2 / 3,
              child: ColoredBox(color: Color(0xFF000000)),
            ),
          ),
        ),
      ),
    );
    // 80% of a 2:3 page, scaled to fill 400 wide: the crop keeps the shape.
    final box = tester.getSize(find.byType(FittedBox));
    expect(box.width, closeTo(400, 0.01));
    expect(box.height, closeTo(600, 0.01));
  });
}
