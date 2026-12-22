import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monterrey/data/models.dart';
import 'package:monterrey/pages/common.dart';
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
}
