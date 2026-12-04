import 'package:flutter_test/flutter_test.dart';
import 'package:monterrey/data/models.dart';

void main() {
  // Chapter 1 is one file with sections 1.1–1.3 inside it (positions 17–28).
  final book = Book({
    'id': 'b',
    'format': 'epub',
    'title': 'Fundamentals',
    'pageCount': 100,
    'wordCount': 25000, // 250 words a position
    'contents': [
      {'title': '1 Introduction', 'level': 0, 'startPosition': 17, 'pages': 12},
      {
        'title': '1.1 Graphics Areas',
        'level': 1,
        'startPosition': 17,
        'pages': 2,
      },
      {
        'title': '1.2 Major Applications',
        'level': 1,
        'startPosition': 19,
        'pages': 2,
      },
      {
        'title': '1.3 Graphics APIs',
        'level': 1,
        'startPosition': 21,
        'pages': 8,
      },
      {'title': '2 Math', 'level': 0, 'startPosition': 29, 'pages': 71},
    ],
  });

  test('the label is the section; minutes run to the end of the chapter', () {
    expect(book.chapterAt(18)?.title, '1.1 Graphics Areas');
    expect(book.chapterAt(20)?.title, '1.2 Major Applications');
    expect(book.chapterAt(18, topLevel: true)?.title, '1 Introduction');
    // 17 + 12 - 18 = 11 positions × 250 words ÷ 250 wpm = 11 minutes.
    expect(book.chapterMinutes(18), 11);
    expect(book.chapterAt(30)?.title, '2 Math');
  });
}
