import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monterrey/data/models.dart';
import 'package:monterrey/data/reading_settings.dart';
import 'package:monterrey/pages/pdf_text_page.dart';
import 'package:monterrey/theme/paper_theme.dart';

void main() {
  testWidgets(
    'a PDF reads as text, page by page, and says when there is none',
    (tester) async {
      final turned = <int>[];
      await tester.pumpWidget(
        MaterialApp(
          home: PdfTextPage(
            book: Book({
              'id': 'b',
              'format': 'pdf',
              'title': 'Guide',
              'pageCount': 4,
            }),
            page: 1,
            pageCount: 4,
            read: (page) async => switch (page) {
              1 => (
                text: 'The keeper wrote down the wind and\nthe hour.',
                recognised: false,
              ),
              2 => (text: 'From a scan.', recognised: true),
              3 => (text: ' ', recognised: false),
              _ => null,
            },
            turned: turned.add,
            colors: PaperColors.paper,
            settings: const ReadingSettings(),
            textScale: 1,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.text('The keeper wrote down the wind and the hour.'),
        findsOneWidget,
      );
      expect(find.textContaining('Read from a scan'), findsNothing);
      await tester.tap(find.byTooltip('Next page'));
      await tester.pumpAndSettle();
      expect(find.text('Page 2 of 4'), findsOneWidget);
      expect(find.textContaining('Read from a scan'), findsOneWidget);
      await tester.tap(find.byTooltip('Next page'));
      await tester.pumpAndSettle();
      expect(find.textContaining('This page has no text'), findsOneWidget);
      await tester.tap(find.byTooltip('Next page'));
      await tester.pumpAndSettle();
      expect(find.textContaining('needs the server'), findsOneWidget);
      expect(turned, [2, 3, 4]);
    },
  );
}
