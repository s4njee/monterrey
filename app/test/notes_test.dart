import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monterrey/data/look_back.dart';
import 'package:monterrey/data/models.dart';
import 'package:monterrey/data/notes_export.dart';
import 'package:monterrey/data/reading_marks.dart';
import 'package:monterrey/data/sync_journal.dart';

SyncRecord note(
  String id,
  int position,
  String quote, {
  String note = '',
  String color = 'paper',
  bool deleted = false,
}) => SyncRecord(
  SyncKind.highlight,
  'b1',
  id,
  DateTime(2026, 11, 23, 12).millisecondsSinceEpoch,
  {
    'locator': {
      'href': 'ch.xhtml',
      'locations': {'position': position},
      'text': {'highlight': quote},
    },
    'note': note,
    'color': color,
    if (deleted) 'deleted': true,
  },
);

void main() {
  final book = Book({
    'id': 'b1',
    'title': 'Middlemarch',
    'authors': ['George Eliot'],
    'pageCount': 100,
    'contents': [
      {'title': 'Book I', 'href': 'b1.xhtml', 'startPosition': 1, 'pages': 50},
      {
        'title': 'Book II',
        'href': 'b2.xhtml',
        'startPosition': 51,
        'pages': 50,
      },
    ],
  });
  final records = [
    note('c', 70, 'a later passage', color: 'rose'),
    note('a', 10, 'Miss Brooke had that kind of beauty', note: 'Opening line'),
    note('b', 20, 'a second passage'),
    note('d', 30, 'gone', deleted: true),
  ];

  test('groups by chapter in reading order, without deleted notes', () {
    final groups = groupNotes(book, records);
    expect(groups.map((g) => g.$1), ['Book I', 'Book II']);
    expect(groups.first.$2.map((n) => n.record.id), ['a', 'b']);
    expect(groups.last.$2.single.record.id, 'c');
  });

  test('filters by text (quote or note) and by colour', () {
    expect(
      groupNotes(book, records, query: 'opening').single.$2.single.record.id,
      'a',
    );
    expect(
      groupNotes(book, records, query: 'BEAUTY').single.$2.single.record.id,
      'a',
    );
    expect(groupNotes(book, records, color: 'rose').single.$1, 'Book II');
    expect(groupNotes(book, records, query: 'nothing like this'), isEmpty);
  });

  test('exports Markdown with headings, quotes, notes and dates', () {
    final md = notesMarkdown(book, records);
    expect(md, startsWith('# Middlemarch\n\n*George Eliot*\n'));
    expect(
      md,
      contains(
        '## Book I\n\n> Miss Brooke had that kind of beauty\n\nOpening line\n',
      ),
    );
    expect(md, contains('<sub>Page 70 · rose · 2026-11-23</sub>'));
    expect(md, isNot(contains('gone')));
    expect(md.indexOf('## Book I'), lessThan(md.indexOf('## Book II')));
  });

  test('every book exports as its own Markdown file in one zip (PR-12)', () {
    final other = Book({
      'id': 'b2',
      'title': 'What/is: Life?',
      'authors': ['Erwin Schrödinger'],
      'pageCount': 40,
    });
    final zip = ZipDecoder().decodeBytes(
      allNotesZip([
        (book, [note('h1', 3, 'A quote')], const []),
        (other, const [], const []),
        (book, [note('h2', 60, 'Second copy')], const []),
      ]),
    );
    expect(zip.files.map((f) => f.name), [
      'Middlemarch - George Eliot.md',
      'What is Life - Erwin Schrödinger.md',
      'Middlemarch - George Eliot (2).md',
    ]);
    final first = utf8.decode(zip.files.first.content as List<int>);
    expect(first, contains('# Middlemarch'));
    expect(first, contains('> A quote'));
  });

  group('the Notes page, as on the web and desktop (B7.1)', () {
    final cases =
        jsonDecode(File('../design/notes.json').readAsStringSync()) as Json;
    final books = [
      for (final value in (cases['books'] as List).cast<Json>())
        (
          Book(value),
          [
            for (final r in (value['highlights'] as List).cast<Json>())
              _synced(SyncKind.highlight, value['id'] as String, r),
          ],
          [
            for (final r in (value['marks'] as List).cast<Json>())
              readingMarkFromSync(
                _synced(SyncKind.mark, value['id'] as String, r),
              )!,
          ]..sort((a, b) => a.createdAt.compareTo(b.createdAt)),
        ),
    ];
    for (final one
        in ((cases['filters'] as Json)['cases'] as List).cast<Json>()) {
      test('filters: ${one['name']}', () {
        final query = one['query'] as String? ?? '';
        final color = one['color'] as String?;
        final tag = one['tag'] as String?;
        expect([
          for (final (book, highlights, pageNotes) in books)
            if (one['book'] == null || one['book'] == book.id) ...[
              for (final (_, notes) in groupNotes(
                book,
                highlights,
                query: query,
                color: color,
                tag: tag,
              ))
                for (final n in notes) n.record.id,
              for (final n in filterPageNotes(
                pageNotes,
                query: query,
                color: color,
                tag: tag,
              ))
                n.id,
            ],
        ], one['ids']);
      });
    }
    test('has the same tags', () {
      final tags = cases['tags'] as Json;
      expect(
        tagsIn([
          for (final (_, highlights, pageNotes) in books) ...[
            for (final r in highlights) noteTags(r.value),
            for (final n in pageNotes) n.tags,
          ],
        ]),
        tags['used'],
      );
      for (final one in (tags['typed'] as List).cast<Json>()) {
        expect(typedTags(one['text'] as String), one['tags']);
      }
    });
    test('looks back at the same highlights, others each day (B7.7)', () {
      for (final one in (cases['lookBack'] as List).cast<Json>()) {
        expect([
          for (final (_, note) in lookBack([
            for (final (book, highlights, _) in books) (book, highlights),
          ], DateTime.parse(one['day'] as String)))
            note.record.id,
        ], one['ids']);
      }
    });
    test('exports the same rows for Readwise', () {
      expect(readwiseCsv(books), cases['readwise']);
    });
    test('exports the same files', () {
      final zip = ZipDecoder().decodeBytes(
        allNotesZip(
          books,
          colorNames: (cases['colorNames'] as Json).cast<String, String>(),
        ),
      );
      expect([
        for (final f in zip.files)
          {'name': f.name, 'text': utf8.decode(f.content as List<int>)},
      ], cases['files']);
    });
  });
}

SyncRecord _synced(SyncKind kind, String bookId, Json record) => SyncRecord(
  kind,
  bookId,
  record['id'] as String,
  record['updatedAt'] as int,
  record['value'] as Json,
);
