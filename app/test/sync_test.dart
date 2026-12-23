import 'dart:io';

import 'package:drift/drift.dart' hide isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monterrey/data/api.dart';
import 'package:monterrey/data/local_library.dart';
import 'package:monterrey/data/models.dart';
import 'package:monterrey/data/reading_sync.dart';
import 'package:monterrey/data/sync_client.dart';
import 'package:monterrey/data/sync_journal.dart';

Json position(int page, int clock) => {
  'locator': {
    'href': 'chapter.xhtml',
    'type': 'application/xhtml+xml',
    'locations': {'position': page, 'totalProgression': page / 100},
  },
  'progressUpdatedAt': clock,
  'totalProgression': page / 100,
};

void main() {
  test('only a newer divergent position needs the reader to decide', () {
    final local = position(17, 100);
    expect(chooseReadingResume(local, position(96, 99), 100).initial, local);
    final adjacent = position(18, 101);
    expect(chooseReadingResume(local, adjacent, 100).initial, adjacent);
    final remote = position(83, 102);
    final decision = chooseReadingResume(local, remote, 100);
    expect(decision.initial, local);
    expect(decision.offer, remote);
    expect(chooseReadingResume({}, remote, 100).offer, isNull);
  });

  test('v1 reading state upgrades into a durable outbox', () async {
    final root = await Directory.systemTemp.createTemp('monterrey-sync-test');
    addTearDown(() => root.delete(recursive: true));
    final file = File('${root.path}/library.sqlite');
    final legacy = _LegacyDatabase(NativeDatabase(file));
    await legacy.customStatement("""
      INSERT INTO reading_state VALUES (
        'account', 'book', 1234, '{"href":"chapter.xhtml","type":"application/xhtml+xml"}', 0.25, 'reading'
      )
    """);
    await legacy.close();

    final upgraded = LocalLibrary(root, NativeDatabase(file));
    addTearDown(upgraded.close);
    final journal = SyncJournal(upgraded);
    final pending = await journal.pending('account');
    expect(pending.map((record) => record.kind).toSet(), {
      SyncKind.progress,
      SyncKind.status,
      SyncKind.opened,
    });
    expect(
      (await upgraded.states('account'))['book']?['progressUpdatedAt'],
      1234000,
    );
    expect(await journal.pending('another account'), isEmpty);
  });

  test('replaying a committed change keeps newer local entries and deletion clocks', () async {
    final local = LocalLibrary(Directory.systemTemp, NativeDatabase.memory());
    addTearDown(local.close);
    final journal = SyncJournal(local);
    final old = SyncRecord(SyncKind.progress, 'book', '', 11, position(12, 11));
    final next = SyncRecord(
      SyncKind.progress,
      'book',
      '',
      20,
      position(13, 20),
    );
    await journal.enqueue('account', old);
    await journal.enqueue('account', next);
    await journal.applyPage('account', [
      SyncRecord(SyncKind.book, 'book', '', 11, position(12, 11), seq: 1),
      const SyncRecord(SyncKind.highlight, 'book', 'note', 22, {
        'deleted': true,
      }, seq: 2),
    ], 2);
    await journal.acknowledge('account', [old], 23);
    const stale = SyncRecord(SyncKind.highlight, 'book', 'note', 21, {
      'note': 'Stale edit',
    });
    await journal.enqueue('account', stale);

    final snapshot = await journal.snapshot('account');
    final merged = snapshot.mergedBook('book', {});
    expect(locatorPosition(merged['locator'] as Json?), 13);
    expect(snapshot.objects(SyncKind.highlight), isEmpty);
    expect(await journal.cursor('account'), 2);
    expect(
      (await journal.pending('account')).map((record) => record.updatedAt),
      [20, 21],
    );
  });

  test(
    'failed pull leaves the written change queued for idempotent replay',
    () async {
      final local = LocalLibrary(Directory.systemTemp, NativeDatabase.memory());
      addTearDown(local.close);
      final journal = SyncJournal(local);
      final api = _SyncApi();
      addTearDown(api.close);
      final coordinator = SyncClient(
        account: 'account',
        api: api,
        journal: journal,
        onChanged: (_) async {},
      );
      addTearDown(coordinator.close);
      await journal.enqueue(
        'account',
        SyncRecord(SyncKind.progress, 'book', '', 100, {
          'locator': position(12, 100)['locator'],
          'totalProgression': 0.12,
        }),
      );
      expect(await coordinator.run(flushProgress: true), isFalse);
      expect(await journal.pending('account'), hasLength(1));
      api.dropPull = false;
      expect(await coordinator.run(flushProgress: true), isTrue);
      expect(await journal.pending('account'), isEmpty);
      expect(api.sent, [100, 100]);
      expect(await journal.cursor('account'), 1);
    },
  );
}

class _LegacyDatabase extends GeneratedDatabase {
  _LegacyDatabase(super.executor);

  @override
  int get schemaVersion => 1;
  @override
  Iterable<TableInfo> get allTables => const [];

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (_) async {
      await customStatement('''
      CREATE TABLE reading_state (
        account TEXT NOT NULL, id TEXT NOT NULL,
        opened INTEGER, locator TEXT, progress REAL, status TEXT,
        PRIMARY KEY (account, id)
      )
    ''');
      await customStatement('''
      CREATE TABLE collection_books (
        account TEXT NOT NULL, name TEXT NOT NULL, id TEXT NOT NULL, book TEXT NOT NULL,
        PRIMARY KEY (account, name, id)
      )
    ''');
      await customStatement('''
      CREATE TABLE settings (
        account TEXT NOT NULL, key TEXT NOT NULL, value TEXT NOT NULL,
        PRIMARY KEY (account, key)
      )
    ''');
    },
  );
}

class _SyncApi extends MonterreyApi {
  _SyncApi() : super(Uri.parse('https://reader.example'));
  bool dropPull = true;
  final sent = <int>[];

  @override
  Future<Json> updateProgress(String id, Json data) async {
    sent.add(data['updatedAt'] as int);
    return position(12, sent.last);
  }

  @override
  Future<Json> syncChanges(int since) async {
    if (dropPull) {
      throw const AppError('Connection interrupted', unreachable: true);
    }
    return {
      'changes': [
        {
          'seq': 1,
          'bookId': 'book',
          'kind': 'book',
          'id': '',
          'value': position(12, 100),
          'updatedAt': 100,
        },
      ],
      'nextCursor': 1,
      'hasMore': false,
    };
  }
}
