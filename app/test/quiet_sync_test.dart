import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monterrey/data/api.dart';
import 'package:monterrey/data/frame_log.dart';
import 'package:monterrey/data/local_library.dart';
import 'package:monterrey/data/models.dart';
import 'package:monterrey/data/session.dart';
import 'package:monterrey/data/sync_client.dart';
import 'package:monterrey/data/sync_journal.dart';
import 'package:monterrey/pages/all_notes_page.dart';
import 'package:monterrey/theme/paper_theme.dart';

/// Quiet while you read (backlog B16.9), thousands of notes (B16.10) and the
/// log of frame times (B16.2).
/// Reads its account's notes without a sign-in.
class _Session extends Session {
  _Session(super.local);
  Future<void> load() => loadAccount();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  SyncRecord note(int i, {int seq = 0, String text = 'A thought'}) =>
      SyncRecord(SyncKind.highlight, 'book${i % 50}', 'h$i', 1000 + i, {
        'locator': {
          'href': 'ch${i % 30}.xhtml',
          'type': 'application/xhtml+xml',
          'locations': {'position': i, 'progression': 0.5},
          'text': {'highlight': 'A passage worth keeping, number $i' * 3},
        },
        'color': 'paper',
        'note': text,
      }, seq: seq);

  test('a sync that brings nothing changes nothing', () async {
    final local = LocalLibrary(Directory.systemTemp, NativeDatabase.memory());
    addTearDown(local.close);
    final api = _Api();
    addTearDown(api.close);
    final told = <bool>[];
    final client = SyncClient(
      account: 'a',
      api: api,
      journal: SyncJournal(local),
      onChanged: (changed) async => told.add(changed),
    );
    addTearDown(client.close);
    api.changes = [_json(note(1, seq: 1))];
    await client.run();
    api.changes = [];
    await client.run();
    expect(told, [true, false]);
  });

  test('with a book open the place waits for a pause, a minute at most', () {
    final client = SyncClient(
      account: 'a',
      api: _Api(),
      journal: SyncJournal(
        LocalLibrary(Directory.systemTemp, NativeDatabase.memory()),
      ),
      onChanged: (_) async {},
    );
    expect(client.interval, const Duration(seconds: 30));
    expect(client.progressDue(100000, 95000), 105000);
    client.quiet = true;
    expect(client.interval, const Duration(minutes: 5));
    // Ten seconds after the last turn.
    expect(client.progressDue(100000, 80000), 110000);
    // Turned all the while: a minute after it was last sent.
    expect(client.progressDue(100000, 45000), 105000);
    client.saving = true;
    expect(client.interval, const Duration(minutes: 15));
  });

  test('with 5,000 notes, a change is taken in within 50 ms', () async {
    final local = LocalLibrary(Directory.systemTemp, NativeDatabase.memory());
    addTearDown(local.close);
    final journal = SyncJournal(local);
    await journal.applyPage('a', [
      for (var i = 0; i < 5000; i++) note(i, seq: i + 1),
    ], 5000);
    expect((await journal.snapshot('a')).remote, hasLength(5000));

    final watch = Stopwatch()..start();
    await journal.applyPage('a', [note(7, seq: 6000, text: 'Changed')], 6000);
    var snapshot = await journal.snapshot('a');
    expect(watch.elapsedMilliseconds, lessThan(50));
    SyncRecord? of(int i) => snapshot.objects(
      SyncKind.highlight,
      bookId: 'book${i % 50}',
    )[(SyncKind.highlight, 'book${i % 50}', 'h$i')];
    expect(of(7)!.value['note'], 'Changed');

    // An older one that comes late doesn't undo it, and what's kept in memory
    // is what the database has.
    await journal.applyPage('a', [note(7, seq: 5)], 6000);
    snapshot = await journal.snapshot('a');
    expect(of(7)!.value['note'], 'Changed');
    final fresh = await SyncJournal(local).snapshot('a');
    expect(
      {for (final r in fresh.remote.values) r.key: r.seq},
      {for (final r in snapshot.remote.values) r.key: r.seq},
    );
    // A server restored from a backup starts it again.
    await journal.startAgain('a', [note(1, seq: 1)], [], 1);
    expect((await journal.snapshot('a')).remote, hasLength(1));
  });

  test('books asked about for the notes are kept', () async {
    final session = Session(
      LocalLibrary(Directory.systemTemp, NativeDatabase.memory()),
    );
    addTearDown(session.dispose);
    final api = session.api = _Api();
    expect(await session.keptBooks(['b1', 'b2']), isEmpty);
    expect((await session.askBooks(['b1', 'gone'])).keys, ['b1']);
    await session.askBooks(['b2']);
    expect(api.details, 3);
    final kept = await session.keptBooks(['b1', 'b2', 'gone']);
    expect(kept.keys, unorderedEquals(['b1', 'b2']));
    expect(kept['b1']!.title, 'Title of b1');
  });

  testWidgets(
    'the Notes page reads 5,000 notes quickly, draws only the rows on '
    'screen and asks for no book known here',
    (tester) async {
      final session = _Session(
        LocalLibrary(Directory.systemTemp, NativeDatabase.memory()),
      );
      final api = session.api = _Api();
      await session.journal.applyPage(session.account, [
        for (var i = 0; i < 5000; i++) note(i, seq: i + 1),
      ], 5000);
      await session.load();
      await session.askBooks([for (var i = 0; i < 50; i++) 'book$i']);
      api.details = 0;

      // Only the reading is timed. Drawing takes as long for 100 notes, and a
      // test's unoptimised build says nothing about the 300 ms on a device.
      final watch = Stopwatch()..start();
      final notes = await session.allNotes();
      await session.keptBooks(notes.keys);
      expect(watch.elapsedMilliseconds, lessThan(100));

      await tester.pumpWidget(
        MaterialApp(
          theme: buildPaperTheme(PaperTheme.day),
          home: AllNotesPage(session: session),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(find.text('Title of book0 · 100'), findsOneWidget);
      expect(find.byType(ListTile), findsWidgets);
      expect(tester.widgetList(find.byType(ListTile)).length, lessThan(40));
      expect(api.details, 0);
      await tester.pumpWidget(const SizedBox());
    },
  );

  test('frame times are logged by screen', () async {
    final folder = Directory.systemTemp.createTempSync('frames');
    addTearDown(() => folder.deleteSync(recursive: true));
    final log = FrameLog(folder: () async => folder);
    await log.start();
    for (var i = 0; i < 100; i++) {
      log.add(i < 95 ? 4 : 20, 6);
    }
    log.entered('Reader (cbz)');
    log.add(2, 12);
    log.left('Reader (cbz)');
    final lines = (await log.stop()).readAsLinesSync();
    expect(lines, hasLength(3));
    expect(lines.first, FrameTimes.header);
    expect(
      lines[1],
      contains(',Library,100,6.0,6.0,20.0,4.0,6.0,95.0%,95.0%,'),
    );
    expect(lines[2], contains(',Reader (cbz),1,12.0,12.0,12.0,'));
  });
}

Json _json(SyncRecord r) => {
  'kind': r.kind.name,
  'bookId': r.bookId,
  'id': r.id,
  'updatedAt': r.updatedAt,
  'value': r.value,
  'seq': r.seq,
};

class _Api extends MonterreyApi {
  _Api() : super(Uri.parse('http://127.0.0.1:9'));
  List<Json> changes = [];
  int details = 0;

  @override
  Future<List<Json>> items(String kind, {bool deleted = false}) async =>
      const [];

  @override
  Future<Json> syncChanges(int cursor) async => {
    'changes': changes,
    'nextCursor': 1,
    'hasMore': false,
  };

  @override
  Future<Book> detail(String id) async {
    details++;
    if (id == 'gone') throw const AppError('Gone', status: 404);
    return Book({'id': id, 'title': 'Title of $id', 'format': 'epub'});
  }
}
