import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monterrey/data/local_library.dart';
import 'package:monterrey/data/models.dart';
import 'package:monterrey/data/reading_marks.dart';
import 'package:monterrey/data/session.dart';
import 'package:monterrey/data/sync_journal.dart';
import 'package:monterrey/pages/reading_marks_sheet.dart';
import 'package:monterrey/theme/paper_theme.dart';

final _book = Book({
  'id': 'book',
  'title': 'Sappho',
  'format': 'epub',
  'pageCount': 50,
});

Json _loc(int page) => {
  'href': 'chapters/$page.xhtml',
  'type': 'application/xhtml+xml',
  'locations': {'position': page, 'progression': 0.5},
};

class _Session extends Session {
  _Session()
    : super(LocalLibrary(Directory.systemTemp, NativeDatabase.memory()));
  final marks = <ReadingMark>[];
  final passages = <SyncRecord>[];

  @override
  Future<List<ReadingMark>> readingMarks(
    String accountKey,
    String bookId,
  ) async => [...marks];

  @override
  List<SyncRecord> highlights(String id) => [...passages];

  @override
  Future<void> nameBookmark(
    String accountKey,
    String bookId,
    ReadingMark mark,
    String name,
  ) async {
    marks[marks.indexOf(mark)] = ReadingMark(
      id: mark.id,
      kind: mark.kind,
      locator: mark.locator,
      note: name,
      createdAt: mark.createdAt,
      updatedAt: mark.updatedAt + 1,
    );
    readingMarksUpdates.value++;
  }

  @override
  Future<bool> toggleBookmark(
    String accountKey,
    Book book,
    Json locator, {
    ShownPage? page,
  }) async {
    final id = bookmarkAnchor(book, locator);
    final old = marks.indexWhere(
      (m) => m.id == id && m.kind == ReadingMarkKind.bookmark,
    );
    if (old < 0) {
      marks.add(
        ReadingMark(
          id: id,
          kind: ReadingMarkKind.bookmark,
          locator: locator,
          createdAt: 1,
          updatedAt: 1,
        ),
      );
    } else {
      marks.removeAt(old);
    }
    readingMarksUpdates.value++;
    return old < 0;
  }

  @override
  Future<void> savePageNote(
    String accountKey,
    String bookId,
    Json locator,
    String text, {
    String? id,
    List<String>? tags,
  }) async {
    marks.removeWhere((m) => m.id == id);
    marks.add(
      ReadingMark(
        id: id ?? 'page-note',
        kind: ReadingMarkKind.pageNote,
        locator: locator,
        note: text,
        tags: tags ?? const [],
        createdAt: 1,
        updatedAt: 1,
      ),
    );
    readingMarksUpdates.value++;
  }

  @override
  Future<void> deleteReadingMark(
    String accountKey,
    String bookId,
    ReadingMark mark,
  ) async {
    marks.remove(mark);
    readingMarksUpdates.value++;
  }

  @override
  Future<void> saveHighlight(
    Book book,
    String id,
    Json data, {
    int after = 0,
    String? accountKey,
  }) async {
    passages.removeWhere((r) => r.id == id);
    if (data['deleted'] != true) {
      passages.add(
        SyncRecord(SyncKind.highlight, book.id, id, after + 1, data),
      );
    }
    syncUpdates.value++;
  }
}

Future<_Session> _mount(
  WidgetTester tester,
  List<Json> opened, {
  ReadingMarksTab tab = ReadingMarksTab.bookmarks,
  VoidCallback? onClose,
  Book? book,
  VoidCallback? onGoToPage,
}) async {
  tester.view.physicalSize = const Size(420, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final session = _Session();
  addTearDown(session.local.close);
  addTearDown(session.dispose);
  await session.saveHighlight(_book, 'quote', {
    'locator': passageLocator(_loc(14), 'Someone will remember us'),
    'note': 'A note attached to the quote',
    'color': 'sage',
  });
  await tester.pumpWidget(
    MaterialApp(
      theme: buildPaperTheme(PaperTheme.day),
      home: Scaffold(
        body: ReadingMarksSheet(
          session: session,
          book: book ?? _book,
          current: _loc(2),
          initialTab: tab,
          onOpen: opened.add,
          onChapter: onGoToPage == null ? null : (_) {},
          onGoToPage: onGoToPage,
          onClose: onClose,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return session;
}

void main() {
  testWidgets('Contents has Go to page (B4.3)', (tester) async {
    var asked = 0;
    await _mount(
      tester,
      [],
      tab: ReadingMarksTab.contents,
      book: Book({
        ..._book.json,
        'contents': [
          {'title': 'Cells', 'href': 'a.xhtml', 'startPosition': 1, 'pages': 9},
        ],
      }),
      onGoToPage: () => asked++,
    );
    await tester.tap(find.text('Go to page'));
    expect(asked, 1);
    expect(find.text('Page 2 · now'), findsOneWidget);
  });

  testWidgets('beside the page, a mark opens and the panel stays (TAB-9)', (
    tester,
  ) async {
    final opened = <Json>[];
    var closed = false;
    await _mount(tester, opened, onClose: () => closed = true);
    await tester.tap(find.text('Bookmark this page'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Page 2'));
    await tester.pumpAndSettle();
    expect(opened.single, _loc(2));
    expect(find.text('Reading marks'), findsOneWidget);
    await tester.tap(find.text('Done'));
    expect(closed, isTrue);
  });

  testWidgets('bookmark tab adds, opens and removes the current place', (
    tester,
  ) async {
    final opened = <Json>[];
    final session = await _mount(tester, opened);
    await tester.tap(find.text('Bookmark this page'));
    await tester.pumpAndSettle();
    expect(find.text('Remove current bookmark'), findsOneWidget);
    await tester.tap(find.text('Page 2'));
    expect(opened.single, _loc(2));
    // A name, with its place under it (B4.2).
    await tester.tap(find.byTooltip('Name bookmark'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'The ghost appears');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.text('The ghost appears'), findsOneWidget);
    expect(find.text('Page 2'), findsOneWidget);
    await tester.tap(find.byTooltip('Remove bookmark'));
    await tester.pumpAndSettle();
    expect(session.marks, isEmpty);
    expect(find.text('No bookmarks yet.'), findsOneWidget);
  });

  testWidgets('page notes can be written and reopened without selecting text', (
    tester,
  ) async {
    final opened = <Json>[];
    final session = await _mount(tester, opened, tab: ReadingMarksTab.notes);
    await tester.tap(find.text('Add note to this page'));
    await tester.pumpAndSettle();
    expect(find.text('Add page note'), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, 'Save'))
          .onPressed,
      isNull,
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'Note'),
      'A standalone note',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'Tags'),
      '#Ghosts, act one',
    );
    await tester.pump();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(session.marks.single.locator, _loc(2));
    expect(session.marks.single.tags, ['Ghosts', 'act one']);
    expect(find.text('#Ghosts  #act one'), findsOneWidget);
    await tester.tap(find.text('A standalone note'));
    expect(opened.single, _loc(2));
    await tester.tap(find.byTooltip('Edit page note'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete note'));
    await tester.pumpAndSettle();
    expect(session.marks, isEmpty);
  });

  testWidgets('a quote takes a style and tags, under named colours (B7.3)', (
    tester,
  ) async {
    final session = await _mount(tester, [], tab: ReadingMarksTab.quotes);
    session.colorNames = {'rose': 'Definition'};
    await tester.tap(find.byTooltip('Quote actions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Edit quote'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, 'Tags'), 'Sappho');
    await tester.tap(find.text('Definition'));
    await tester.ensureVisible(find.text('Underline'));
    await tester.tap(find.text('Underline'));
    await tester.pump();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(session.passages.single.value, containsPair('style', 'underline'));
    expect(session.passages.single.value, containsPair('color', 'rose'));
    expect(session.passages.single.value['tags'], ['Sappho']);
    await tester.tap(find.widgetWithText(ChoiceChip, '#Sappho'));
    await tester.pumpAndSettle();
    expect(find.text('“Someone will remember us”'), findsOneWidget);
  });

  testWidgets('removing the note attached to a passage preserves its quote', (
    tester,
  ) async {
    final opened = <Json>[];
    final session = await _mount(tester, opened, tab: ReadingMarksTab.notes);
    await tester.tap(find.byTooltip('Edit note'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete note'));
    await tester.pumpAndSettle();
    expect(find.text('A note attached to the quote'), findsNothing);
    expect(session.passages.single.value['note'], '');
    await tester.tap(find.text('Quotes').first);
    await tester.pumpAndSettle();
    final quote = find.text('“Someone will remember us”');
    expect(quote, findsOneWidget);
    await tester.tap(quote);
    expect(locatorPosition(opened.single), 14);
  });
}
