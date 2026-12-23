import 'dart:convert';

import 'package:drift/drift.dart';

import 'local_library.dart';
import 'models.dart';

enum SyncKind {
  book,
  progress,
  status,
  opened,
  highlight,
  collection,
  mark,
  word,

  /// The reader's rating and review of a book, and each time they read it
  /// (B10.8).
  review,
  reading,

  /// Time spent reading (B10.9): sent, never received.
  session,
}

/// Whether this build knows a kind of change the server sent: a newer server
/// may send kinds an older app can't read, and those are skipped.
bool knownSyncKind(Object? kind) => SyncKind.values.any((k) => k.name == kind);

typedef SyncKey = (SyncKind, String, String);

class SyncRecord {
  const SyncRecord(
    this.kind,
    this.bookId,
    this.id,
    this.updatedAt,
    this.value, {
    this.seq = 0,
    this.attempts = 0,
    this.retryAt = 0,
  });

  factory SyncRecord.fromServer(Json json) => SyncRecord(
    SyncKind.values.byName(json['kind'] as String),
    json['bookId'] as String,
    json['id'] as String,
    json['updatedAt'] as int,
    json['value'] as Json,
    seq: json['seq'] as int,
  );

  final SyncKind kind;
  final String bookId;
  final String id;
  final int updatedAt;
  final Json value;
  final int seq;
  final int attempts;
  final int retryAt;

  SyncKey get key => (kind, bookId, id);
}

class SyncSnapshot {
  SyncSnapshot(this.remote, this.pending)
    : queued = {for (final record in pending) record.key: record};

  final Map<SyncKey, SyncRecord> remote;
  final Map<SyncKey, SyncRecord> queued;
  final List<SyncRecord> pending;

  Json remoteBook(String id) => remote[(SyncKind.book, id, '')]?.value ?? {};

  Json mergedBook(String id, Json fallback) {
    final base = {...fallback, ...remoteBook(id)};
    for (final kind in [SyncKind.progress, SyncKind.status, SyncKind.opened]) {
      final change = queued[(kind, id, '')];
      final clock = '${kind.name}UpdatedAt';
      if (change == null || change.updatedAt <= (base[clock] as int? ?? 0)) {
        continue;
      }
      switch (kind) {
        case SyncKind.progress:
          base.addAll(change.value);
        case SyncKind.status:
          base['status'] = change.value['status'];
        case SyncKind.opened:
          base['lastOpenedAt'] = change.updatedAt ~/ 1000;
        default:
          break;
      }
      base[clock] = change.updatedAt;
    }
    return base;
  }

  Map<SyncKey, SyncRecord> objects(SyncKind kind, {String? bookId}) {
    final objects = <SyncKey, SyncRecord>{
      for (final record in remote.values)
        if (record.kind == kind && (bookId == null || record.bookId == bookId))
          record.key: record,
    };
    for (final change in pending) {
      if (change.kind != kind || (bookId != null && change.bookId != bookId)) {
        continue;
      }
      if (change.updatedAt > (objects[change.key]?.updatedAt ?? 0)) {
        objects[change.key] = change;
      }
    }
    objects.removeWhere((_, record) => record.value['deleted'] == true);
    return objects;
  }
}

class SyncJournal {
  SyncJournal(this.local);
  final LocalLibrary local;

  /// What the server sent, as read once from the database and kept in step
  /// with it: with thousands of notes, reading it all again at each turned page
  /// would show as a stutter (B16.10).
  final _remote = <String, Map<SyncKey, SyncRecord>>{};

  /// Changes to send. A time a book was read goes before the shelf it comes from,
  /// which would otherwise start another one on the server.
  Future<List<SyncRecord>> pending(String account) async =>
      (await local
              .customSelect(
                '''
        SELECT * FROM sync_outbox WHERE account = ?
        ORDER BY kind != 'reading', updated_at, kind
      ''',
                variables: [Variable(account)],
              )
              .get())
          .map(_row)
          .toList();

  Future<SyncSnapshot> snapshot(String account) => local.transaction(() async {
    final remote = _remote[account] ??= {
      for (final row
          in await local
              .customSelect(
                'SELECT * FROM sync_cache WHERE account = ?',
                variables: [Variable(account)],
              )
              .get())
        if (_row(row) case final record) record.key: record,
    };
    return SyncSnapshot(remote, await pending(account));
  });

  SyncRecord _row(QueryRow row) => SyncRecord(
    SyncKind.values.byName(row.read<String>('kind')),
    row.read<String>('book_id'),
    row.read<String>('item_id'),
    row.read<int>('updated_at'),
    jsonDecode(row.read<String>('payload')) as Json,
    seq: row.data['seq'] as int? ?? 0,
    attempts: row.data['attempts'] as int? ?? 0,
    retryAt: row.data['retry_at'] as int? ?? 0,
  );

  Future<void> enqueue(String account, SyncRecord record) =>
      local.customStatement(
        '''
    INSERT INTO sync_outbox (account, kind, book_id, item_id, updated_at, payload)
    VALUES (?, ?, ?, ?, ?, ?)
    ON CONFLICT (account, kind, book_id, item_id) DO UPDATE SET
      updated_at = excluded.updated_at, payload = excluded.payload, attempts = 0, retry_at = 0
    WHERE excluded.updated_at > sync_outbox.updated_at
  ''',
        [
          account,
          record.kind.name,
          record.bookId,
          record.id,
          record.updatedAt,
          jsonEncode(record.value),
        ],
      );

  Future<void> defer(String account, SyncRecord record, int retryAt) =>
      local.customStatement(
        '''
    UPDATE sync_outbox SET attempts = attempts + 1, retry_at = ?
    WHERE account = ? AND kind = ? AND book_id = ? AND item_id = ? AND updated_at = ?
  ''',
        [
          retryAt,
          account,
          record.kind.name,
          record.bookId,
          record.id,
          record.updatedAt,
        ],
      );

  Future<int> cursor(String account) async =>
      int.tryParse(await local.setting(account, 'syncCursor') ?? '') ?? 0;

  Future<void> applyPage(
    String account,
    List<SyncRecord> records,
    int cursor,
  ) async {
    await local.transaction(() => _write(account, records, cursor));
    final remote = _remote[account];
    if (remote == null) return;
    for (final record in records) {
      if (record.seq > (remote[record.key]?.seq ?? -1)) {
        remote[record.key] = record;
      }
    }
  }

  Future<void> _write(
    String account,
    List<SyncRecord> records,
    int cursor,
  ) async {
    for (final record in records) {
      await local.customStatement(
        '''
        INSERT INTO sync_cache (account, kind, book_id, item_id, seq, updated_at, payload)
        VALUES (?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT (account, kind, book_id, item_id) DO UPDATE SET
          seq = excluded.seq, updated_at = excluded.updated_at, payload = excluded.payload
        WHERE excluded.seq > sync_cache.seq
      ''',
        [
          account,
          record.kind.name,
          record.bookId,
          record.id,
          record.seq,
          record.updatedAt,
          jsonEncode(record.value),
        ],
      );
    }
    if (cursor > await this.cursor(account)) {
      await local.setSetting(account, 'syncCursor', '$cursor');
    }
  }

  /// What this device last had from the server that is newer than in [records],
  /// as changes to send. Deletions are left out: what a backup brought back
  /// stays back.
  Future<List<SyncRecord>> newerThan(
    String account,
    List<SyncRecord> records,
  ) async {
    final theirs = {for (final record in records) record.key: record};
    final newer = <SyncRecord>[];
    for (final record in (await snapshot(account)).remote.values) {
      final mine = record.value;
      switch (record.kind) {
        case SyncKind.book:
          final other = theirs[record.key]?.value ?? const {};
          void add(SyncKind kind, Json value) {
            final clock = '${kind.name}UpdatedAt';
            final at = mine[clock] as int? ?? 0;
            if (at <= (other[clock] as int? ?? 0)) return;
            newer.add(SyncRecord(kind, record.bookId, '', at, value));
          }
          if (mine['locator'] is Map) {
            add(SyncKind.progress, {
              'locator': mine['locator'],
              'totalProgression': mine['totalProgression'] ?? 0,
            });
          }
          add(SyncKind.status, {'status': mine['status'] ?? ''});
          add(SyncKind.opened, {'opened': true});
        case SyncKind.highlight:
        case SyncKind.collection:
        case SyncKind.mark:
        case SyncKind.word:
        case SyncKind.review:
        case SyncKind.reading:
          if (mine['deleted'] == true ||
              record.updatedAt <= (theirs[record.key]?.updatedAt ?? 0)) {
            continue;
          }
          newer.add(
            SyncRecord(
              record.kind,
              record.bookId,
              record.id,
              record.updatedAt,
              mine,
            ),
          );
        case SyncKind.progress:
        case SyncKind.status:
        case SyncKind.opened:
        case SyncKind.session:
          break;
      }
    }
    return newer;
  }

  /// Replaces what's kept from the server with [records], all it has now, and
  /// queues [resend]. For a server restored from a backup, whose changes are
  /// numbered from an earlier point.
  Future<void> startAgain(
    String account,
    List<SyncRecord> records,
    List<SyncRecord> resend,
    int cursor,
  ) async {
    _remote.remove(account);
    await local.transaction(() async {
      await local.customStatement('DELETE FROM sync_cache WHERE account = ?', [
        account,
      ]);
      await local.setSetting(account, 'syncCursor', '0');
      await _write(account, records, cursor);
      for (final record in resend) {
        await enqueue(account, record);
      }
    });
    _remote.remove(account);
  }

  Future<void> acknowledge(
    String account,
    List<SyncRecord> sent,
    int syncedAt,
  ) => local.transaction(() async {
    for (final record in sent) {
      await local.customStatement(
        '''
        DELETE FROM sync_outbox WHERE account = ? AND kind = ? AND book_id = ?
          AND item_id = ? AND updated_at = ?
      ''',
        [account, record.kind.name, record.bookId, record.id, record.updatedAt],
      );
    }
    await local.setSetting(account, 'syncedAt', '$syncedAt');
  });
}
