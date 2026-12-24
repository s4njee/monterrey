import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monterrey/data/local_library.dart';
import 'package:monterrey/data/models.dart';
import 'package:monterrey/data/reading_marks.dart';
import 'package:monterrey/data/session.dart';
import 'package:monterrey/data/sync_journal.dart';
import 'package:monterrey/pages/all_notes_page.dart';
import 'package:monterrey/pages/look_back.dart';
import 'package:monterrey/theme/paper_theme.dart';
import 'package:monterrey/ui/share_quote.dart';

import 'test_fonts.dart';

SyncRecord _quote(String book, String id, String words, String color) =>
    SyncRecord(SyncKind.highlight, book, id, 1, {
      'locator': {
        'href': 'a.xhtml',
        'locations': {'position': 1},
        'text': {'highlight': words},
      },
      'color': color,
      'note': '',
    });

class _Session extends Session {
  _Session()
    : super(LocalLibrary(Directory.systemTemp, NativeDatabase.memory()));

  @override
  Future<Map<String, (List<SyncRecord>, List<ReadingMark>)>> allNotes() async =>
      {
        'one': (
          [
            _quote('one', 'a', 'a rose passage', 'rose'),
            _quote('one', 'b', 'a sage passage', 'sage'),
          ],
          [
            const ReadingMark(
              id: 'n',
              kind: ReadingMarkKind.pageNote,
              locator: {
                'href': 'a.xhtml',
                'locations': {'position': 2},
              },
              note: 'a page note',
              tags: ['Nature'],
              createdAt: 1,
              updatedAt: 1,
            ),
          ],
        ),
        'two': ([_quote('two', 'c', 'another rose', 'rose')], []),
      };

  Map<String, String>? named;
  @override
  Future<void> nameColors(Map<String, String> names) async {
    colorNames = named = names;
  }

  @override
  Future<Map<String, Book>> keptBooks(Iterable<String> ids) async => {
    for (final id in ids)
      id: Book({
        'id': id,
        'title': 'Book $id',
        'format': 'epub',
        'pageCount': 9,
      }),
  };
}

void main() {
  setUpAll(loadAppFonts);

  testWidgets('past highlights show in the library once asked for (B7.7)', (
    tester,
  ) async {
    final session = _Session();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildPaperTheme(PaperTheme.day),
        home: Scaffold(body: LookBack(session: session)),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('From your highlights'), findsNothing);
    session.looksBack = true;
    session.syncUpdates.notifyListeners();
    await tester.pumpAndSettle();
    expect(find.text('From your highlights'), findsOneWidget);
    expect(find.text('“a sage passage”'), findsOneWidget);
  });

  testWidgets('a quote becomes a picture (B7.7)', (tester) async {
    final book = Book({
      'id': 'a',
      'title': 'A title',
      'authors': ['Ada'],
    });
    final sizes = await tester.runAsync(() async {
      Future<(int, int)> size(String quote) async {
        final png = await quotePicture(quote, book, PaperTheme.day.colors);
        final view = ByteData.sublistView(png);
        return (view.getUint32(16), view.getUint32(20));
      }

      return (await size('Short.'), await size('Many words. ' * 80));
    });
    expect(sizes!.$1, (1080, 1080));
    expect(sizes.$2.$1, 1080);
    expect(sizes.$2.$2, greaterThan(1080));
  });

  testWidgets('a quote is shown as a picture before it is shared (B7.7)', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildPaperTheme(PaperTheme.day),
        home: AllNotesPage(session: _Session()),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Share quote').first);
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 500)),
    );
    await tester.pumpAndSettle();
    expect(
      find.bySemanticsLabel('“a rose passage”\n— Book one'),
      findsOneWidget,
    );
    expect(find.text('Share picture'), findsOneWidget);
    expect(find.text('Share text'), findsOneWidget);
  });

  testWidgets('a phone keeps the title on one line (B7.10)', (tester) async {
    tester.view
      ..physicalSize = const Size(320, 640)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildPaperTheme(PaperTheme.day),
        home: AllNotesPage(session: _Session()),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.getSize(find.text('Notes')).height, lessThan(60));
    await tester.tap(find.byTooltip('More'));
    await tester.pumpAndSettle();
    expect(find.text('Comic bookmarks'), findsOneWidget);
    expect(find.text('Export for Readwise'), findsOneWidget);
  });

  testWidgets('the Notes page is filtered by colour (B7.1)', (tester) async {
    final session = _Session();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildPaperTheme(PaperTheme.day),
        home: AllNotesPage(session: session),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('a sage passage'), findsOneWidget);
    expect(find.text('a page note'), findsOneWidget);
    expect(find.text('Lavender'), findsNothing);

    await tester.tap(find.text('Rose'));
    await tester.pumpAndSettle();
    expect(find.text('a rose passage'), findsOneWidget);
    expect(find.text('another rose'), findsOneWidget);
    expect(find.text('a sage passage'), findsNothing);
    expect(find.text('a page note'), findsNothing);

    await tester.tap(find.text('Any colour'));
    await tester.pumpAndSettle();
    expect(find.text('a page note'), findsOneWidget);

    // A tag, and a name for a colour (B7.3).
    await tester.tap(find.widgetWithText(ChoiceChip, '#Nature'));
    await tester.pumpAndSettle();
    expect(find.text('a page note'), findsOneWidget);
    expect(find.text('a rose passage'), findsNothing);
    await tester.tap(find.widgetWithText(ChoiceChip, '#Nature'));
    await tester.tap(find.text('Name colours'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, 'Rose'), 'Disagree');
    await tester.tap(find.text('Save names'));
    await tester.pumpAndSettle();
    expect(session.named, {'rose': 'Disagree'});
    expect(find.widgetWithText(ChoiceChip, 'Disagree'), findsOneWidget);
  });
}
