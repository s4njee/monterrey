import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monterrey/data/models.dart';
import 'package:monterrey/pages/common.dart';
import 'package:monterrey/reader/reading_place.dart';
import 'package:monterrey/theme/paper_theme.dart';

void main() {
  testWidgets('Contents says the printed page being read (B4.3)', (
    tester,
  ) async {
    final book = Book({
      'id': 'b',
      'title': 'Biology',
      'format': 'epub',
      'pageCount': 20,
      'contents': [
        {'title': 'Cells', 'href': 'a.xhtml', 'startPosition': 1, 'pages': 9},
        {'title': 'Genes', 'href': 'b.xhtml', 'startPosition': 10, 'pages': 11},
      ],
    });
    Future<void> show(String? printed) => tester.pumpWidget(
      MaterialApp(
        theme: buildPaperTheme(PaperTheme.day),
        home: Scaffold(
          body: ChapterRows(
            chapters: book.contents,
            position: 12,
            printedPage: printed,
            onSelected: (_) {},
          ),
        ),
      ),
    );
    await show('213–214');
    expect(find.text('Page 213–214 · now'), findsOneWidget);
    await show(null);
    expect(find.text('Page 12 · now'), findsOneWidget);
  });

  testWidgets('sections open under their chapter, each with its page and '
      'length (B4.4)', (tester) async {
    Json entry(String title, int level, int start, int pages) => {
      'title': title,
      'href': '$title.xhtml',
      'level': level,
      'startPosition': start,
      'pages': pages,
    };
    final book = Book({
      'format': 'epub',
      'pageCount': 40,
      'wordCount': 10000,
      'contents': [
        entry('One', 0, 3, 20),
        entry('One, part two', 1, 13, 10),
        entry('Two', 0, 23, 18),
      ],
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: buildPaperTheme(PaperTheme.day),
        home: Scaffold(
          body: ChapterRows(
            chapters: book.contents,
            position: 14,
            pageLabels: const ['i', 'ii', '1'],
            length: ReadingPlace(book, 250).chapterLength,
            onSelected: (_) {},
          ),
        ),
      ),
    );
    expect(find.text('Page 1 · 20 min'), findsOneWidget);
    expect(find.text('Page 23 · 18 min'), findsOneWidget);
    expect(find.text('One, part two'), findsNothing);
    await tester.tap(find.byTooltip('Expand chapters'));
    await tester.pump();
    expect(find.text('One, part two'), findsOneWidget);
    expect(find.text('Page 13 · 10 min'), findsOneWidget);
  });
}
