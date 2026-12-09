import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monterrey/data/local_library.dart';
import 'package:monterrey/data/models.dart';
import 'package:monterrey/data/notes_export.dart';
import 'package:monterrey/data/reading_marks.dart';
import 'package:monterrey/data/sync_journal.dart';

Book book(String id, String format) =>
    Book({'id': id, 'title': 'A book', 'format': format, 'pageCount': 20});

Json place(int page, {String href = 'chapter.xhtml', double offset = 0.25}) => {
  'href': href,
  'type': 'application/xhtml+xml',
  'locations': {
    'position': page,
    'progression': offset,
    'fragments': ['epubcfi(/32)'],
  },
};

void main() {
  test(
    'multiple bookmarks and page notes persist and are account/book scoped',
    () async {
      final root = await Directory.systemTemp.createTemp('monterrey-marks-');
      addTearDown(() => root.delete(recursive: true));
      final path = File('${root.path}/library.sqlite');
      final first = LocalLibrary(root, NativeDatabase(path));
      final comic = book('comic-id', 'cbz');
      final another = book('novel-id', 'epub');
      final p3 = place(3, href: '003.png');
      final p10 = place(10, href: '010.png');
      expect(await first.toggleBookmark('reader1', comic, p3), isTrue);
      expect(await first.toggleBookmark('reader1', comic, p10), isTrue);
      expect(await first.toggleBookmark('reader2', comic, p3), isTrue);
      expect(await first.toggleBookmark('reader1', another, place(2)), isTrue);
      await first.savePageNote(
        'reader1',
        comic.id,
        p10,
        '  A panel to revisit  ',
      );
      await first.savePageNote(
        'reader1',
        comic.id,
        p10,
        'Second note at the same page',
      );
      await first.close();

      final reopened = LocalLibrary(root, NativeDatabase(path));
      addTearDown(reopened.close);
      final marks = await reopened.readingMarks('reader1', comic.id);
      final bookmarks = marks.where((m) => m.kind == ReadingMarkKind.bookmark);
      final notes = marks.where((m) => m.kind == ReadingMarkKind.pageNote);
      expect(
        bookmarks.map((m) => locatorPosition(m.locator)),
        unorderedEquals([3, 10]),
      );
      expect(
        notes.map((m) => m.note),
        unorderedEquals(['A panel to revisit', 'Second note at the same page']),
      );
      expect(notes.every((m) => m.locator['href'] == '010.png'), isTrue);
      expect(await reopened.readingMarks('reader2', comic.id), hasLength(1));
      expect(await reopened.readingMarks('reader1', another.id), hasLength(1));
      expect(
        await reopened.toggleBookmark(
          'reader1',
          comic,
          place(3, href: 'renamed.png'),
        ),
        isFalse,
      );

      final note = notes.first;
      await reopened.savePageNote(
        'reader1',
        comic.id,
        note.locator,
        'Edited',
        id: note.id,
      );
      final edited = (await reopened.readingMarks(
        'reader1',
        comic.id,
      )).singleWhere((m) => m.id == note.id);
      expect(edited.note, 'Edited');
      expect(edited.createdAt, note.createdAt);
      expect(edited.locator, p10);
      await reopened.deleteReadingMark('reader1', comic.id, note.kind, note.id);
      expect(await reopened.readingMarks('reader1', comic.id), hasLength(2));
      expect(await SyncJournal(reopened).pending('reader1'), isEmpty);
    },
  );

  test(
    'v2 upgrades without clearing existing offline EPUB highlights',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'monterrey-marks-upgrade-',
      );
      addTearDown(() => root.delete(recursive: true));
      final path = File('${root.path}/library.sqlite');
      final old = LocalLibrary(root, NativeDatabase(path));
      await SyncJournal(old).enqueue(
        'reader',
        SyncRecord(SyncKind.highlight, 'epub', 'quote', 1, {
          'locator': passageLocator(place(2), 'A selected passage'),
          'note': 'My older synced note',
        }),
      );
      await old.customStatement('DROP TABLE reading_marks');
      await old.customStatement('PRAGMA user_version = 2');
      await old.close();

      final upgraded = LocalLibrary(root, NativeDatabase(path));
      addTearDown(upgraded.close);
      final quotes = (await SyncJournal(upgraded).snapshot('reader'))
          .objects(SyncKind.highlight);
      expect(quotes.values.single.value['note'], 'My older synced note');
      final ebook = book('epub', 'epub');
      expect(await upgraded.toggleBookmark('reader', ebook, place(4)), isTrue);
      expect(await upgraded.readingMarks('reader', ebook.id), hasLength(1));
    },
  );

  test('EPUB offsets and selected-passage anchors stay distinct', () {
    final ebook = book('epub', 'epub');
    final a = place(2);
    final b = place(2, offset: 0.5);
    expect(bookmarkAnchor(ebook, a), isNot(bookmarkAnchor(ebook, b)));
    expect(
      bookmarkAnchor(ebook, a),
      bookmarkAnchor(ebook, place(2, href: '/chapter.xhtml')),
    );
    final first = passageLocator(a, 'Repeated phrase');
    final same = passageLocator({
      ...a,
      'locations': {
        'fragments': ['epubcfi(/32)'],
        'progression': 0.25,
        'position': 2,
      },
    }, 'Repeated phrase');
    expect(samePassage(first, same), isTrue);
    expect(samePassage(first, passageLocator(b, 'Repeated phrase')), isFalse);
    expect((first['locations'] as Json)['fragments'], ['epubcfi(/32)']);
  });

  test('Markdown includes page notes even without any quotes', () {
    final pdf = book('pdf', 'pdf');
    final markdown = notesMarkdown(
      pdf,
      [],
      pageNotes: [
        ReadingMark(
          id: 'note',
          kind: ReadingMarkKind.pageNote,
          locator: place(12),
          createdAt: 0,
          updatedAt: 0,
          note: 'A standalone note',
        ),
      ],
    );
    expect(markdown, contains('## Page notes\n\nA standalone note'));
    expect(markdown, contains('Page 12'));
    expect(markdown, isNot(contains('No notes')));
  });
}
