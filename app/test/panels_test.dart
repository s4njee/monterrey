import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:monterrey/reader/panels.dart';

/// The cases are shared with the web reader (web/src/reader/panels.test.ts).
void main() {
  final spec = jsonDecode(
    File('../design/panels.json').readAsStringSync(),
  ) as Map<String, dynamic>;
  for (final c in (spec['cases'] as List).cast<Map<String, dynamic>>()) {
    test(c['name'], () {
      final width = c['width'] as int, height = c['height'] as int;
      final black = c['gutter'] == 'black';
      final ink = black ? [210, 190, 170] : [90, 110, 130];
      final ground = switch (c['gutter']) {
        'black' => [0, 0, 0],
        'newsprint' => [236, 220, 178],
        _ => [255, 255, 255],
      };
      final data = Uint8List(width * height * 4);
      for (var p = 0; p < width * height; p++) {
        data.setAll(p * 4, [...ground, 255]);
      }
      final rects = [
        for (final r in c['rects'] as List) (r as List).cast<int>(),
      ];
      for (final [x0, y0, x1, y1] in rects) {
        for (var y = y0; y < y1; y++) {
          for (var x = x0; x < x1; x++) {
            data.setAll((y * width + x) * 4, [...ink, 255]);
          }
        }
      }
      for (final frame in (c['frames'] as List?) ?? const []) {
        final [x0, y0, x1, y1] = (frame as List).cast<int>();
        for (var y = y0; y < y1; y++) {
          for (var x = x0; x < x1; x++) {
            if (x == x0 || x == x1 - 1 || y == y0 || y == y1 - 1) {
              data.setAll((y * width + x) * 4, [...ink, 255]);
            }
          }
        }
      }
      final found = findPanels(data, width, height, c['rtl'] as bool);
      final expected = c.containsKey('boxes')
          ? [for (final b in c['boxes'] as List) (b as List).cast<int>()]
          : [for (final n in (c['panels'] as List).cast<int>()) rects[n]];
      expect(found, hasLength(expected.length));
      for (var n = 0; n < expected.length; n++) {
        final [x0, y0, x1, y1] = expected[n];
        expect(found[n].left, closeTo(x0 / width, 1e-3));
        expect(found[n].top, closeTo(y0 / height, 1e-3));
        expect(found[n].right, closeTo(x1 / width, 1e-3));
        expect(found[n].bottom, closeTo(y1 / height, 1e-3));
      }
    });
  }
}
