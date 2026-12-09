import 'package:flutter_test/flutter_test.dart';
import 'package:monterrey/data/models.dart';
import 'package:monterrey/data/reading_marks.dart';
import 'package:monterrey/reader/go_to_page.dart';

void main() {
  test('printed PDF numbers find their page, ignoring case', () {
    const pages = PrintedPages(
      labels: ['i', 'ii', 'iii', 'iv', '1', '2', 'A-1'],
      pages: 7,
    );
    expect(pages.find('IV')!.index, 3);
    expect(pages.find(' 2 ')!.index, 5);
    expect(pages.find('a-1')!.index, 6);
    // Printed numbers win: there is no file page 7 by number here.
    expect(pages.find('7'), isNull);
    expect(pages.find(''), isNull);
    expect(pages.find('v'), isNull);
    expect(pages.labelOf(1), 'i');
    expect(pages.labelOf(5), '1');
    expect(pages.hint, 'i to A-1, as printed');
  });

  test('plain numbers go to that page of the file', () {
    const pages = PrintedPages.plain(25);
    expect(pages.find('18')!.page, 18);
    expect(pages.find('0'), isNull);
    expect(pages.find('26'), isNull);
    expect(pages.find('iv'), isNull);
    expect(pages.labelOf(3), isNull);
    expect(pages.hint, '1 to 25');
  });

  test('an EPUB page list labels places, not every page', () {
    const pages = PrintedPages(labels: ['1', '2', '3'], pages: 493);
    expect(pages.find('3')!.index, 2);
    expect(pages.labelOf(2), isNull);
  });

  test('a label that is its own page number adds nothing', () {
    const pages = PrintedPages(labels: ['i', '2'], pages: 2);
    expect(pages.labelOf(2), isNull);
    expect(pages.labelOf(1), 'i');
  });

  test('page notes in a PDF say the printed page', () {
    final book = Book({
      'id': 'b',
      'title': 'Biology',
      'format': 'pdf',
      'pageCount': 6,
      'pageLabels': ['i', 'ii', '1', '2', '3', '4'],
    });
    final locator = {
      'href': 'publication.pdf',
      'type': 'application/pdf',
      'locations': {
        'position': 5,
        'fragments': ['page=5'],
      },
    };
    expect(markLocationLabel(book, locator), 'Page 3');
  });
}
