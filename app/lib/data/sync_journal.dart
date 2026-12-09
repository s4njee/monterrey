import 'dart:convert';

import 'package:drift/drift.dart';

import 'local_library.dart';
import 'models.dart';

enum SyncKind { book, progress, status, opened, highlight, collection, mark }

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
  SyncSnapshot(List<SyncRecord> cache, this.pending)
    : remote = {for (final record in cache) record.key: record},
      queued = {for (final record in pending) record.key: record};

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

  Future<List<SyncRecord>> pending(String account) async =>
      (await local
              .customSelect(
                '''
        SELECT * FROM sync_outbox WHERE account = ? ORDER BY updated_at, kind
      ''',
                variables: [Variable(account)],
              )
              .get())
          .map(_row)
          .toList();

  Future<SyncSnapshot> snapshot(String account) => local.transaction(
    () async => SyncSnapshot(
      (await local
              .customSelect(
                'SELECT * FROM sync_cache WHERE account = ?',
                variables: [Variable(account)],
              )
              .get())
          .map(_row)
          .toList(),
      await pending(account),
    ),
  );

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
  ) => local.transaction(() async {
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
  });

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
