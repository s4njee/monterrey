import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:monterrey/reader/pdf_crop.dart';

void main() {
  final shared =
      jsonDecode(File('../design/pdf-crop.json').readAsStringSync()) as Map;

  for (final page in (shared['boxes'] as List).cast<Map<String, dynamic>>()) {
    test('ink: ${page['name']}', () {
      final (w, h) = (page['width'] as int, page['height'] as int);
      final light = Uint8List(w * h)..fillRange(0, w * h, page['paper'] as int);
      for (final mark in (page['ink'] as List).cast<List<dynamic>>()) {
        final m = mark.cast<int>();
        for (var y = m[1]; y < m[1] + m[3]; y += m.length > 5 ? m[5] : 1) {
          light.fillRange(y * w + m[0], y * w + m[0] + m[2], m[4]);
        }
      }
      final found = inkBox(light, w, h);
      switch (page['box']) {
        case null:
          expect(found, isNull);
        case 'whole':
          expect(found!.whole, isTrue);
        case final List<dynamic> box:
          expect(
            found!.box,
            PageBox(box[0] / w, box[1] / h, box[2] / w, box[3] / h),
          );
      }
    });
  }

  for (final book in (shared['books'] as List).cast<Map<String, dynamic>>()) {
    test('crop: ${book['name']}', () {
      final crop = PdfCrop.find({
        for (final MapEntry(:key, :value) in (book['pages'] as Map).entries)
          int.parse(key as String): switch (value) {
            null => null,
            'whole' => const PageInk.whole(),
            _ => PageInk(PageBox.parse(value)!),
          },
      });
      for (final (got, want) in [
        (crop.odd, book['odd'] as List),
        (crop.even, book['even'] as List),
      ]) {
        for (var i = 0; i < 4; i++) {
          expect(got.sides[i], closeTo(want[i] as num, 0.0005));
        }
      }
      expect(crop.whole, book['whole']);
    });
  }

  test('the pages read', () {
    for (final sample
        in (shared['samples'] as List).cast<Map<dynamic, dynamic>>()) {
      expect(cropSample(sample['count'] as int), sample['pages']);
    }
  });

  test('sides moved by hand keep some of the page', () {
    expect(PageSide.left.move(PageBox.all, 0.9).left, 0.7);
    expect(PageSide.bottom.move(PageBox.all, 0.9).bottom, 0.3);
    expect(PageSide.top.move(PageBox.all, -1).top, 0);
    expect(PageSide.right.cut(PageSide.right.move(PageBox.all, 0.25)), 0.25);
  });

  test('saved and read back; anything broken is dropped', () {
    const crop = PdfCrop(
      odd: PageBox(0.1, 0.1, 0.9, 0.9),
      even: PageBox(0.05, 0.1, 0.85, 0.9),
      whole: [1],
      on: false,
    );
    final back = PdfCrop.parse(jsonDecode(jsonEncode(crop.toJson())))!;
    expect(back.toJson(), crop.toJson());
    expect(back.of(1), PageBox.all);
    expect(back.of(2), crop.even);
    expect(
      PdfCrop.parse({
        'odd': [0, 0, 1],
        'even': null,
      }),
      isNull,
    );
    expect(
      PdfCrop.parse({
        'odd': [0.5, 0, 0.1, 1],
        'even': [0, 0, 1, 1],
      }),
      isNull,
    );
  });
}
