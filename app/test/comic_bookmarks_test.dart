import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monterrey/data/local_library.dart';
import 'package:monterrey/data/models.dart';
import 'package:monterrey/data/reading_marks.dart';
import 'package:monterrey/data/session.dart';
import 'package:monterrey/pages/comic_bookmarks_page.dart';
import 'package:monterrey/pages/reading_marks_sheet.dart';
import 'package:monterrey/theme/paper_theme.dart';

/// A bookmark on a comic keeps a small picture of its page (B8.9).
final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
);

final _comic = Book({
  'id': 'comic',
  'title': 'Saga 1',
  'format': 'cbz',
  'pageCount': 20,
});
final _novel = Book({'id': 'novel', 'title': 'Sappho', 'format': 'epub'});

ReadingMark _mark(String id, int page, int at) => ReadingMark(
  id: id,
  kind: ReadingMarkKind.bookmark,
  locator: {
    'href': '$page.png',
    'type': 'image/png',
    'locations': {'position': page},
  },
  createdAt: at,
  updatedAt: at,
);

class _Session extends Session {
  _Session()
    : super(LocalLibrary(Directory.systemTemp, NativeDatabase.memory()));
  final asked = <(String, int)>[];

  @override
  Future<List<ReadingMark>> readingMarks(String accountKey, String id) async =>
      [_mark('a', 3, 1)];

  @override
  Future<Map<String, List<ReadingMark>>> allBookmarks() async => {
    'comic': [_mark('b', 9, 5), _mark('a', 3, 1)],
    'novel': [_mark('c', 2, 7)],
  };

  @override
  Future<Book?> bookById(String id) async =>
      {'comic': _comic, 'novel': _novel}[id];

  @override
  Future<Uint8List?> bookmarkPicture(Book book, int page) async {
    asked.add((book.id, page));
    return _png;
  }
}

void main() {
  test(
    'a picture is kept on the device; without one or a server, none',
    () async {
      final root = await Directory.systemTemp.createTemp('bookmark-pictures');
      addTearDown(() => root.delete(recursive: true));
      final session = Session(LocalLibrary(root, NativeDatabase.memory()));
      expect(await session.bookmarkPicture(_comic, 3), isNull);
      expect(await session.hasBookmarkPicture(_comic, 3), isFalse);
      await session.keepBookmarkPicture(_comic, 3, _png);
      expect(await session.hasBookmarkPicture(_comic, 3), isTrue);
      expect(await session.bookmarkPicture(_comic, 3), _png);
      expect(await session.bookmarkPicture(_comic, 4), isNull);
    },
  );

  testWidgets("a comic's bookmarks show their page", (tester) async {
    final session = _Session();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildPaperTheme(PaperTheme.day),
        home: Scaffold(
          body: ReadingMarksSheet(
            session: session,
            book: _comic,
            onOpen: (_) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('bookmark-picture')), findsOneWidget);
    expect(session.asked, [('comic', 3)]);
  });

  testWidgets('one list has the bookmarks of every comic, newest first', (
    tester,
  ) async {
    final session = _Session();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildPaperTheme(PaperTheme.day),
        home: ComicBookmarksPage(session: session),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Saga 1'), findsOneWidget);
    expect(find.text('Sappho'), findsNothing);
    expect(find.byKey(const ValueKey('bookmark-picture')), findsNWidgets(2));
    expect(session.asked, [('comic', 9), ('comic', 3)]);
    expect(
      tester.getTopLeft(find.byKey(const ValueKey('bookmark-comic-b'))).dx,
      lessThan(
        tester.getTopLeft(find.byKey(const ValueKey('bookmark-comic-a'))).dx,
      ),
    );
  });
}
