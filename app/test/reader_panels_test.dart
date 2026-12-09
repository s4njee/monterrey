import 'package:flutter_readium/flutter_readium.dart' hide Chapter;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monterrey/pages/book_search_sheet.dart';
import 'package:monterrey/pages/reader_side_panel.dart';
import 'package:monterrey/theme/paper_theme.dart';

Locator _match(int i) => Locator(
  href: 'chapter$i.xhtml',
  type: 'application/xhtml+xml',
  text: LocatorText(before: 'went to ', highlight: 'Bath', after: ' in $i'),
);

void main() {
  testWidgets('the search panel steps through matches and stays open (TAB-9)', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1366, 1024);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final opened = <Locator>[];
    final queries = <String>[];
    var closed = false;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildPaperTheme(PaperTheme.day),
        home: Scaffold(
          body: Row(
            children: [
              const Expanded(child: SizedBox()),
              SizedBox(
                width: readerPanelWidth,
                child: BookSearchSheet(
                  search: (query) async => [
                    for (var i = 1; i <= 3; i++)
                      TextSearchResult(
                        locator: _match(i),
                        chapterTitle: 'Chapter $i',
                      ),
                  ],
                  initial: 'Bath',
                  onQuery: queries.add,
                  onOpen: opened.add,
                  onClose: () => closed = true,
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(queries, ['Bath']);
    expect(find.text('3 matches'), findsOneWidget);
    await tester.tap(find.text('Chapter 1'));
    await tester.pump();
    await tester.tap(find.text('Chapter 2'));
    await tester.pump();
    // Still open, with the match on the page marked.
    expect(opened, [_match(1), _match(2)]);
    expect(find.text('Search in book'), findsOneWidget);
    bool? marked(String row) => tester
        .widget<Semantics>(
          find.ancestor(
            of: find.text(row),
            matching: find.byWidgetPredicate(
              (w) => w is Semantics && w.properties.selected != null,
            ),
          ),
        )
        .properties
        .selected;
    expect(marked('Chapter 2'), isTrue);
    expect(marked('Chapter 1'), isFalse);
    await tester.tap(find.text('Done'));
    expect(closed, isTrue);
  });

  testWidgets('as a sheet, a match closes it with the match', (tester) async {
    Locator? result;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildPaperTheme(PaperTheme.day),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async => result = await showModalBottomSheet(
                context: context,
                isScrollControlled: true,
                builder: (_) => BookSearchSheet(
                  search: (query) async => [
                    TextSearchResult(locator: _match(1), chapterTitle: 'One'),
                  ],
                  initial: 'Bath',
                ),
              ),
              child: const Text('Search'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Search'));
    await tester.pumpAndSettle();
    expect(find.text('Done'), findsNothing);
    await tester.tap(find.text('One'));
    await tester.pumpAndSettle();
    expect(result, _match(1));
    expect(find.text('Search in book'), findsNothing);
  });
}
