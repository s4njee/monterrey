import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monterrey/data/api.dart';
import 'package:monterrey/data/local_library.dart';
import 'package:monterrey/data/models.dart';
import 'package:monterrey/data/sync_client.dart';
import 'package:monterrey/data/sync_journal.dart';

/// A server restored from a backup numbers its changes from an earlier point, so
/// the cursor and the numbers this device keeps mean nothing there any more.
void main() {
  late LocalLibrary local;
  late SyncJournal journal;
  late _Server server;
  late SyncClient client;

  setUp(() {
    local = LocalLibrary(Directory.systemTemp, NativeDatabase.memory());
    journal = SyncJournal(local);
    server = _Server();
    client = SyncClient(
      account: 'account',
      api: server,
      journal: journal,
      onChanged: (_) async {},
    );
  });
  tearDown(() async {
    client.close();
    server.close();
    await local.close();
  });

  Json book(int page, int clock, {String status = 'reading'}) => {
    'locator': {
      'href': 'c.xhtml',
      'type': 'application/xhtml+xml',
      'locations': {'position': page},
    },
    'totalProgression': page / 100,
    'progressUpdatedAt': clock,
    'status': status,
    'statusUpdatedAt': 10,
    'openedUpdatedAt': clock,
  };
  Json change(int seq, String kind, String book, String id, int at, Json v) => {
    'seq': seq,
    'kind': kind,
    'bookId': book,
    'id': id,
    'updatedAt': at,
    'value': v,
  };
  Future<int> page(String id) async {
    final merged = (await journal.snapshot('account')).mergedBook(id, {});
    return ((merged['locator'] as Json)['locations'] as Json)['position']
        as int;
  }

  /// What this device had before the restore.
  Future<void> before() async {
    server.changes = [
      change(40, 'book', 'a', '', 20, book(20, 20)),
      change(41, 'book', 'b', '', 50, book(50, 50)),
      change(42, 'highlight', 'a', 'old', 15, {'note': 'old'}),
      change(43, 'highlight', 'a', 'since', 60, {'note': 'since'}),
      change(44, 'highlight', 'a', 'removed', 61, {'deleted': true}),
      change(45, 'review', 'gone', '', 62, {'rating': 4, 'text': ''}),
    ];
    expect(await client.run(), isTrue);
    expect(await journal.cursor('account'), 45);
    expect(server.asked, [0, 42]);
    server.asked.clear();
    // The backup: b is at an earlier page, 'since' isn't there and 'removed' is.
    // Another device has read a since the restore.
    server.changes = [
      change(10, 'highlight', 'a', 'old', 15, {'note': 'old'}),
      change(11, 'highlight', 'a', 'removed', 16, {'note': 'back'}),
      change(12, 'book', 'b', '', 12, book(12, 12)),
      change(13, 'book', 'a', '', 70, book(70, 70)),
    ];
  }

  Future<void> check() async {
    expect(await page('a'), 70, reason: 'a change with a lower number');
    expect(await page('b'), 50, reason: 'the newer place kept here');
    final notes = (await journal.snapshot('account'))
        .objects(SyncKind.highlight);
    expect(
      {for (final r in notes.values) r.id: r.value['note']},
      {'old': 'old', 'since': 'since', 'removed': 'back'},
    );
    expect(await client.run(flushProgress: true), isTrue);
    expect(server.sent, {'progress b 50', 'state b 50', 'highlight a since'});
    expect(await journal.pending('account'), isEmpty);
  }

  test('a restored server is read again, and gets what it lost', () async {
    await before();
    server.history = 'two';
    expect(await client.run(), isTrue);
    expect(server.asked, [45, 0, 12]);
    expect(await journal.cursor('account'), 13);
    await check();
    expect(server.asked, [45, 0, 12, 13], reason: 'only once');
  });

  test('a backup put back by hand is noticed by its lower cursor', () async {
    await before();
    expect(await client.run(), isTrue);
    await check();
  });

  test('the numbers having caught up makes no difference', () async {
    await before();
    server.history = 'two';
    server.changes.add(change(90, 'book', 'a', '', 80, book(80, 80)));
    expect(await client.run(), isTrue);
    expect(await page('a'), 80);
    final notes = (await journal.snapshot('account'))
        .objects(SyncKind.highlight);
    expect(notes, hasLength(3));
  });

  test('an interrupted reading starts over and loses nothing', () async {
    await before();
    server.history = 'two';
    server.failAfter = 1;
    expect(await client.run(), isFalse);
    expect(await page('b'), 50);
    expect(await journal.cursor('account'), 45);
    server.failAfter = null;
    expect(await client.run(), isTrue);
    await check();
  });

  test('an older server, which names no history, is left alone', () async {
    server.history = null;
    server.changes = [change(5, 'book', 'a', '', 20, book(20, 20))];
    expect(await client.run(), isTrue);
    expect(await client.run(), isTrue);
    expect(server.asked, [0, 5]);
    expect(server.sent, isEmpty);
  });
}

class _Server extends MonterreyApi {
  _Server() : super(Uri.parse('https://reader.example'));

  String? history = 'one';
  List<Json> changes = [];
  int? failAfter;
  final asked = <int>[];
  final sent = <String>{};

  @override
  Future<Json> syncChanges(int since) async {
    if (failAfter == 0) throw const AppError('Gone', unreachable: true);
    if (failAfter != null) failAfter = failAfter! - 1;
    asked.add(since);
    final found = changes.where((c) => (c['seq'] as int) > since).toList();
    final some = found.take(3).toList(); // more than one page
    final latest = changes.last['seq'] as int;
    return {
      'changes': some,
      'nextCursor': some.isNotEmpty
          ? some.last['seq']
          : (since > latest ? latest : since),
      'hasMore': found.length > some.length,
      'history': ?history,
    };
  }

  @override
  Future<Book> detail(String id) async => id == 'gone'
      ? throw const AppError('not found', status: 404)
      : Book({'id': id, 'title': id});

  @override
  Future<Json> updateProgress(String id, Json data) async {
    sent.add('progress $id ${data['updatedAt']}');
    return {};
  }

  @override
  Future<Json> updateState(String id, Json data) async {
    sent.add('state $id ${data['updatedAt']}');
    return {};
  }

  @override
  Future<Json> updateHighlight(String id, String highlight, Json data) async {
    sent.add('highlight $id $highlight');
    return {};
  }
}
