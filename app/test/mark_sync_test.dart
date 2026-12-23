import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monterrey/data/api.dart';
import 'package:monterrey/data/local_library.dart';
import 'package:monterrey/data/models.dart';
import 'package:monterrey/data/reading_marks.dart';
import 'package:monterrey/data/session.dart';
import 'package:monterrey/data/sync_client.dart';
import 'package:monterrey/data/sync_journal.dart';

Json _page(int n) => {
  'href': 'publication.pdf',
  'type': 'application/pdf',
  'locations': {
    'position': n,
    'fragments': ['page=$n'],
  },
};

void main() {
  test('bookmarks and page notes go through sync (PR-8)', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final local = LocalLibrary(Directory.systemTemp, NativeDatabase.memory());
    final session = Session(local);
    addTearDown(session.dispose);
    final key = session.account;
    final book = Book({
      'id': 'b1',
      'title': 'Biology',
      'format': 'pdf',
      'pageCount': 10,
    });

    // A note from before marks synced moves into the journal, once.
    await local.savePageNote(key, 'b1', _page(2), 'Kept on the device');
    var marks = await session.readingMarks(key, 'b1');
    expect(marks.single.note, 'Kept on the device');
    expect(await local.readingMarks(key, 'b1'), isEmpty);

    expect(await session.toggleBookmark(key, book, _page(3)), isTrue);
    expect(await session.toggleBookmark(key, book, _page(3)), isFalse);
    expect(await session.toggleBookmark(key, book, _page(4)), isTrue);
    marks = await session.readingMarks(key, 'b1');
    expect(marks.map((m) => m.kind), [
      ReadingMarkKind.pageNote,
      ReadingMarkKind.bookmark,
    ]);

    // A name, and a bookmark on another page of the spread being shown (B4.2).
    await session.nameBookmark(key, 'b1', marks.last, ' The cell ');
    final named = (await session.readingMarks(key, 'b1')).last;
    expect((named.note, named.createdAt), ('The cell', marks.last.createdAt));
    const spread = ShownPage.pages([4, 5]);
    expect(
      await session.toggleBookmark(key, book, _page(5), page: spread),
      isFalse,
    );
    expect(await session.readingMarks(key, 'b1'), hasLength(1));
    expect(
      await session.toggleBookmark(key, book, _page(4), page: spread),
      isTrue,
    );

    final note = marks.first;
    await session.savePageNote(key, 'b1', _page(2), ' Edited ', id: note.id);
    final edited = (await session.readingMarks(key, 'b1')).first;
    expect(edited.note, 'Edited');
    expect(edited.createdAt, note.createdAt);
    await session.deleteReadingMark(key, 'b1', edited);
    marks = await session.readingMarks(key, 'b1');
    expect(marks.single.kind, ReadingMarkKind.bookmark);

    final pending = await session.journal.pending(key);
    expect(pending.every((r) => r.kind == SyncKind.mark), isTrue);
    expect(
      pending.where((r) => r.value['deleted'] == true).map((r) => r.id),
      containsAll([note.id, storageKey(bookmarkAnchor(book, _page(3)))]),
    );
  });

  test('marks are sent and received; unknown kinds are skipped', () async {
    final local = LocalLibrary(Directory.systemTemp, NativeDatabase.memory());
    addTearDown(local.close);
    final journal = SyncJournal(local);
    final api = _MarkApi();
    addTearDown(api.close);
    final client = SyncClient(
      account: 'account',
      api: api,
      journal: journal,
      onChanged: (_) async {},
    );
    addTearDown(client.close);
    await journal.enqueue(
      'account',
      SyncRecord(
        SyncKind.mark,
        'b1',
        'n1',
        100,
        readingMarkValue(ReadingMarkKind.pageNote, _page(2), 'Mine', 100),
      ),
    );
    expect(await client.run(), isTrue);
    expect(api.sent, ['b1/n1']);
    final snapshot = await journal.snapshot('account');
    final marks = snapshot
        .objects(SyncKind.mark, bookId: 'b1')
        .values
        .map(readingMarkFromSync)
        .nonNulls;
    expect(marks.map((m) => m.note), ['From the other tablet']);
    expect(await journal.cursor('account'), 2);
  });
}

class _MarkApi extends MonterreyApi {
  _MarkApi() : super(Uri.parse('https://reader.example'));
  final sent = <String>[];

  @override
  Future<Json> updateMark(String id, String mark, Json data) async {
    sent.add('$id/$mark');
    return {};
  }

  @override
  Future<Json> syncChanges(int since) async => {
    'changes': [
      {
        'seq': 1,
        'bookId': 'b1',
        'kind': 'mark',
        'id': 'n2',
        'value': readingMarkValue(
          ReadingMarkKind.pageNote,
          _page(5),
          'From the other tablet',
          90,
        ),
        'updatedAt': 90,
      },
      {
        'seq': 2,
        'bookId': 'b1',
        'kind': 'something-newer',
        'id': 'x',
        'value': <String, dynamic>{},
        'updatedAt': 95,
      },
    ],
    'nextCursor': 2,
    'hasMore': false,
  };
}
