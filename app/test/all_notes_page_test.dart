import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monterrey/data/local_library.dart';
import 'package:monterrey/data/models.dart';
import 'package:monterrey/data/reading_marks.dart';
import 'package:monterrey/data/session.dart';
import 'package:monterrey/data/sync_journal.dart';
import 'package:monterrey/pages/all_notes_page.dart';
import 'package:monterrey/theme/paper_theme.dart';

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
  Future<Book?> bookById(String id) async =>
      Book({'id': id, 'title': 'Book $id', 'format': 'epub', 'pageCount': 9});
}

void main() {
  testWidgets('the Notes page is filtered by colour (B7.1)', (tester) async {
    final session = _Session();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildPaperTheme(PaperTheme.day),
        home: AllNotesPage(session: session),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('“a sage passage”'), findsOneWidget);
    expect(find.text('a page note'), findsOneWidget);
    expect(find.text('Lavender'), findsNothing);

    await tester.tap(find.text('Rose'));
    await tester.pumpAndSettle();
    expect(find.text('“a rose passage”'), findsOneWidget);
    expect(find.text('“another rose”'), findsOneWidget);
    expect(find.text('“a sage passage”'), findsNothing);
    expect(find.text('a page note'), findsNothing);

    await tester.tap(find.text('Any colour'));
    await tester.pumpAndSettle();
    expect(find.text('a page note'), findsOneWidget);

    // A tag, and a name for a colour (B7.3).
    await tester.tap(find.widgetWithText(ChoiceChip, '#Nature'));
    await tester.pumpAndSettle();
    expect(find.text('a page note'), findsOneWidget);
    expect(find.text('“a rose passage”'), findsNothing);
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
