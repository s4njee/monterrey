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
}
