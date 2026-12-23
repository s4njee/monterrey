import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:monterrey/reader/book_fonts.dart';

void main() {
  final cases =
      (jsonDecode(File('../design/book-fonts.json').readAsStringSync())
              as Map)['cases']
          as List;
  group('namesFont (design/book-fonts.json)', () {
    for (final c in cases.cast<Map>()) {
      test(c['name'] as String, () {
        final resources = [
          for (final r in (c['resources'] as List).cast<Map>())
            (href: r['href'] as String, type: r['type'] as String?),
        ];
        expect(
          namesFont((c['css'] as List).cast<String>(), resources),
          c['names'],
        );
      });
    }
  });

  test('reads a book file: the typography fixture names no font, the fidelity '
      'fixture does', () async {
    // Its stylesheet asks for serif, which isn't a font of the book's own.
    expect(
      await epubNamesFont(
        File('../desktop/core/tests/fixtures/typography.epub'),
      ),
      isFalse,
    );
    expect(
      await epubNamesFont(
        File('../desktop/core/tests/fixtures/epub3-fidelity.epub'),
      ),
      isTrue,
    );
    expect(await epubNamesFont(File('missing.epub')), isNull);
  });
}
