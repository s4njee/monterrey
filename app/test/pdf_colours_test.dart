import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monterrey/reader/pdf_colours.dart';

Color _hex(String value) =>
    Color(0xFF000000 | int.parse(value.substring(1), radix: 16));

void main() {
  final design = jsonDecode(
    File('../design/pdf-colours.json').readAsStringSync(),
  );

  test('dark pages take the theme and keep the hues', () {
    for (final entry in design['cases'] as List) {
      final matrix = darkPdfColours(_hex(entry['bg']), _hex(entry['ink']))!;
      (entry['colours'] as Map).forEach((from, to) {
        final colour = _hex(from as String);
        final page = [colour.r * 255, colour.g * 255, colour.b * 255];
        final wanted = _hex(to as String);
        final expected = [wanted.r * 255, wanted.g * 255, wanted.b * 255];
        for (var c = 0; c < 3; c++) {
          final row = matrix.sublist(c * 5, c * 5 + 5);
          final got =
              row[0] * page[0] + row[1] * page[1] + row[2] * page[2] + row[4];
          expect(got.clamp(0, 255), closeTo(expected[c], 1), reason: from);
        }
      });
    }
  });

  test('a light theme leaves pages as made', () {
    expect(darkPdfColours(Colors.white, Colors.black), isNull);
  });
}
