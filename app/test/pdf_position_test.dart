import 'package:flutter_test/flutter_test.dart';
import 'package:monterrey/reader/pdf_position.dart';

void main() {
  test('PDF positions are pages, read back from any client', () {
    expect(pdfLocator(6, 12), {
      'href': 'publication.pdf',
      'type': 'application/pdf',
      'locations': {
        'position': 6,
        'fragments': ['page=6'],
        'progression': 0,
        'totalProgression': 0.5,
      },
    });
    expect(pdfPage(pdfLocator(6, 12), 12), 6);
    // Readium names the file its own way and may send only a fragment.
    expect(
      pdfPage({
        'href': '/book.pdf',
        'locations': {
          'fragments': ['page=9'],
        },
      }, 12),
      9,
    );
    expect(pdfPage({'href': 'book.pdf#page=3'}, 12), 3);
    expect(
      pdfPage({
        'href': 'x',
        'locations': {'totalProgression': 0.25},
      }, 12),
      3,
    );
    expect(
      pdfPage({
        'href': 'x',
        'locations': {'position': 40},
      }, 12),
      12,
    );
    expect(pdfPage(null, 12), isNull);
  });

  test('a passage keeps its page, lines and words, as the web saves it', () {
    final passage = pdfPassage(
      3,
      12,
      rects: [
        [0.1, 0.2, 0.5, 0.2234567],
        [-0.1, 0.23, 1.2, 0.25],
      ],
      text: 'moss and lichen',
      before: 'On ',
      after: ' grow',
    );
    expect(pdfPage(passage, 12), 3);
    expect(pdfRects(passage), [
      [0.1, 0.2, 0.5, 0.22346],
      [0.0, 0.23, 1.0, 0.25],
    ]);
    expect(passage['text'], {
      'before': 'On ',
      'highlight': 'moss and lichen',
      'after': ' grow',
    });
  });

  test('lines that make no sense are not drawn', () {
    expect(pdfRects(pdfLocator(1, 2)), isEmpty);
    expect(
      pdfRects({
        'locations': {
          'rects': [
            [0.5, 0.1, 0.2, 0.2],
            [0, 0, 1],
            ['a', 0, 1, 1],
            [0, 0, 2, 1],
            'x',
          ],
        },
      }),
      isEmpty,
    );
  });
}
