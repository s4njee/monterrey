import 'dart:io';
import 'dart:ui' show Size;

import 'package:flutter_test/flutter_test.dart';
import 'package:monterrey/data/models.dart';
import 'package:monterrey/reader/fixed_layout.dart';

void main() {
  group('viewportSize', () {
    test('reads the width and height', () {
      expect(
        viewportSize(
          '<head><meta charset="utf-8"/>'
          '<meta name="viewport" content="width=600, height=800"/></head>',
        ),
        const Size(600, 800),
      );
    });
    test('takes the attributes in any order and case', () {
      expect(
        viewportSize("<META CONTENT='height=1200,width=900' NAME='viewport'>"),
        const Size(900, 1200),
      );
    });
    test('needs both sizes', () {
      expect(
        viewportSize('<meta name="viewport" content="width=device-width"/>'),
        isNull,
      );
      expect(viewportSize('<p>No viewport</p>'), isNull);
    });
  });

  group('fixedPadding', () {
    const page = Size(600, 800);
    test('narrows a landscape screen to a spread of two pages', () {
      // Two 3:4 pages 1,359 tall need 2,038.5 of the 2,560 across.
      expect(fixedPadding(const Size(2560, 1359), page, 2), 260);
    });
    test('narrows it more for one page', () {
      expect(fixedPadding(const Size(2560, 1359), page, 1), 770);
    });
    test('leaves an upright screen alone: the page fits its width', () {
      expect(fixedPadding(const Size(1600, 2400), page, 1), 0);
    });
    test('leaves the reader alone until the page size is known', () {
      expect(fixedPadding(const Size(2560, 1359), null, 2), 0);
    });
  });

  test('a fixed-layout book counts pages left rather than minutes', () {
    final book = Book({
      'id': 'p',
      'format': 'epub',
      'layout': 'fixed',
      'title': 'A Fox in the Grass',
      'pageCount': 9,
      'wordCount': 90,
    });
    expect(book.fixed, isTrue);
    expect(book.paged, isFalse);
    expect(book.countsPages, isTrue);
    expect(book.chapterMinutes(2), isNull);
    expect(Book({'format': 'epub'}).countsPages, isFalse);
  });

  test('reads the page size from the picture-book fixture', () async {
    final fixture = File(
      '../tools/sample-library/books/Books/Fixtures/picture-book.epub',
    );
    if (!fixture.existsSync()) {
      markTestSkipped('Run tools/sample-library/make_fixtures.py first');
      return;
    }
    expect(await fixedPageSize(fixture.path), const Size(600, 800));
  });
}
