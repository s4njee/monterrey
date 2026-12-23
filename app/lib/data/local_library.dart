import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:path_provider/path_provider.dart';

import 'models.dart';
import 'reading_marks.dart';

String storageKey(String value) =>
    sha256.convert(utf8.encode(value)).toString();

class LocalLibrary extends GeneratedDatabase {
  LocalLibrary(this.directory, QueryExecutor executor) : super(executor);

  static Future<LocalLibrary> open() async {
    final root = await getApplicationSupportDirectory();
    return LocalLibrary(
      root,
      NativeDatabase.createInBackground(File('${root.path}/library.sqlite')),
    );
  }

  final Directory directory;

  @override
  int get schemaVersion => 3;
  @override
  Iterable<TableInfo> get allTables => const [];

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (_) async {
      await customStatement('''
        CREATE TABLE downloads (
          account TEXT NOT NULL, id TEXT NOT NULL, book TEXT NOT NULL,
          PRIMARY KEY (account, id)
        )
      ''');
      await customStatement('''
        CREATE TABLE reading_state (
          account TEXT NOT NULL, id TEXT NOT NULL,
          opened INTEGER, locator TEXT, progress REAL, status TEXT,
          PRIMARY KEY (account, id)
        )
      ''');
      await customStatement('''
        CREATE TABLE settings (
          account TEXT NOT NULL, key TEXT NOT NULL, value TEXT NOT NULL,
          PRIMARY KEY (account, key)
        )
      ''');
      await _createSyncTables();
      await customStatement(
        'ALTER TABLE reading_state ADD COLUMN progress_clock INTEGER',
      );
      await _createReadingMarks();
    },
    onUpgrade: (_, from, to) async {
      if (from < 2) {
        await transaction(() async {
          await _createSyncTables();
          await customStatement(
            'ALTER TABLE reading_state ADD COLUMN progress_clock INTEGER',
          );
          await customStatement('''
            UPDATE reading_state SET progress_clock = COALESCE(opened * 1000, 1)
            WHERE locator IS NOT NULL
          ''');
          await customStatement("""
            INSERT INTO sync_outbox (account, kind, book_id, item_id, updated_at, payload)
            SELECT account, 'progress', id, '', progress_clock,
              json_object('locator', json(locator), 'totalProgression', COALESCE(progress, 0))
            FROM reading_state WHERE progress_clock IS NOT NULL
          """);
          await customStatement("""
            INSERT INTO sync_outbox (account, kind, book_id, item_id, updated_at, payload)
            SELECT account, 'status', id, '', COALESCE(opened * 1000, 1), json_object('status', status)
            FROM reading_state WHERE status IS NOT NULL
          """);
          await customStatement("""
            INSERT INTO sync_outbox (account, kind, book_id, item_id, updated_at, payload)
            SELECT account, 'opened', id, '', opened * 1000, '{"opened":true}'
            FROM reading_state WHERE opened IS NOT NULL
          """);
          await customStatement("""
            INSERT INTO sync_outbox (account, kind, book_id, item_id, updated_at, payload)
            SELECT account, 'collection', id, name, 1, json_object('book', json(book), 'deleted', json('false'))
            FROM collection_books
          """);
        });
      }
      if (from < 3) await _createReadingMarks();
    },
  );

  Future<void> _createReadingMarks() => customStatement('''
    CREATE TABLE reading_marks (
      account TEXT NOT NULL, book_id TEXT NOT NULL, kind TEXT NOT NULL,
      id TEXT NOT NULL, locator TEXT NOT NULL, note TEXT NOT NULL,
      created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL,
      PRIMARY KEY (account, book_id, kind, id)
    )
  ''');

  Future<List<ReadingMark>> readingMarks(String account, String bookId) async =>
      (await customSelect(
            'SELECT * FROM reading_marks WHERE account = ? AND book_id = ? ORDER BY created_at, id',
            variables: [Variable(account), Variable(bookId)],
          ).get())
          .map(
            (row) => ReadingMark(
              id: row.read<String>('id'),
              kind: ReadingMarkKind.values.byName(row.read<String>('kind')),
              locator: jsonDecode(row.read<String>('locator')) as Json,
              note: row.read<String>('note'),
              createdAt: row.read<int>('created_at'),
              updatedAt: row.read<int>('updated_at'),
            ),
          )
          .toList();

  /// Every device-only mark of [account], from before marks synced (PR-8).
  Future<List<(String, ReadingMark)>> localReadingMarks(String account) async =>
      (await customSelect(
            'SELECT * FROM reading_marks WHERE account = ? ORDER BY created_at, id',
            variables: [Variable(account)],
          ).get())
          .map(
            (row) => (
              row.read<String>('book_id'),
              ReadingMark(
                id: row.read<String>('id'),
                kind: ReadingMarkKind.values.byName(row.read<String>('kind')),
                locator: jsonDecode(row.read<String>('locator')) as Json,
                note: row.read<String>('note'),
                createdAt: row.read<int>('created_at'),
                updatedAt: row.read<int>('updated_at'),
              ),
            ),
          )
          .toList();

  Future<bool> toggleBookmark(String account, Book book, Json locator) {
    if (!hasReadingAnchor(locator)) {
      throw ArgumentError('A bookmark needs a reading position.');
    }
    final id = storageKey(bookmarkAnchor(book, locator));
    return transaction(() async {
      final existing = await customSelect(
        'SELECT id FROM reading_marks WHERE account = ? AND book_id = ? AND kind = ? AND id = ?',
        variables: [
          Variable(account),
          Variable(book.id),
          Variable(ReadingMarkKind.bookmark.name),
          Variable(id),
        ],
      ).getSingleOrNull();
      if (existing != null) {
        await deleteReadingMark(account, book.id, ReadingMarkKind.bookmark, id);
        return false;
      }
      await _writeReadingMark(
        account,
        book.id,
        ReadingMarkKind.bookmark,
        id,
        locator,
        '',
      );
      return true;
    });
  }

  Future<void> savePageNote(
    String account,
    String bookId,
    Json locator,
    String text, {
    String? id,
  }) {
    final note = text.trim();
    if (!hasReadingAnchor(locator) || note.isEmpty || note.length > 4000) {
      throw ArgumentError(
        'A page note needs a reading position and note text.',
      );
    }
    return _writeReadingMark(
      account,
      bookId,
      ReadingMarkKind.pageNote,
      id ?? newReadingMarkId(),
      locator,
      note,
    );
  }

  Future<void> _writeReadingMark(
    String account,
    String bookId,
    ReadingMarkKind kind,
    String id,
    Json locator,
    String note,
  ) {
    final now = DateTime.now().millisecondsSinceEpoch;
    return customStatement(
      '''
      INSERT INTO reading_marks (account, book_id, kind, id, locator, note, created_at, updated_at)
      VALUES (?, ?, ?, ?, ?, ?, ?, ?)
      ON CONFLICT (account, book_id, kind, id) DO UPDATE SET
        locator = excluded.locator, note = excluded.note, updated_at = excluded.updated_at
    ''',
      [account, bookId, kind.name, id, jsonEncode(locator), note, now, now],
    );
  }

  Future<void> deleteReadingMark(
    String account,
    String bookId,
    ReadingMarkKind kind,
    String id,
  ) => customStatement(
    'DELETE FROM reading_marks WHERE account = ? AND book_id = ? AND kind = ? AND id = ?',
    [account, bookId, kind.name, id],
  );

  Future<void> _createSyncTables() async {
    await customStatement('''
      CREATE TABLE sync_outbox (
        account TEXT NOT NULL, kind TEXT NOT NULL, book_id TEXT NOT NULL,
        item_id TEXT NOT NULL, updated_at INTEGER NOT NULL, payload TEXT NOT NULL,
        attempts INTEGER NOT NULL DEFAULT 0, retry_at INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY (account, kind, book_id, item_id)
      )
    ''');
    await customStatement('''
      CREATE TABLE sync_cache (
        account TEXT NOT NULL, kind TEXT NOT NULL, book_id TEXT NOT NULL,
        item_id TEXT NOT NULL, seq INTEGER NOT NULL,
        updated_at INTEGER NOT NULL, payload TEXT NOT NULL,
        PRIMARY KEY (account, kind, book_id, item_id)
      )
    ''');
  }

  String downloadDirectory(String account) => 'books/$account';

  /// Comics are kept as CBZ: a CBR is downloaded repacked as one.
  String filename(Book book) =>
      '${storageKey(book.id)}.${book.comic ? 'cbz' : book.format}';
  File download(String account, Book book) =>
      File('${directory.path}/${downloadDirectory(account)}/${filename(book)}');

  /// A bookmarked page's small picture (B8.9).
  File bookmarkPicture(String account, String bookId, int page) => File(
    '${directory.path}/bookmarks/$account/${storageKey(bookId)}-$page.pic',
  );

  File cover(String account, String path) =>
      File('${directory.path}/covers/$account/${storageKey(path)}.jpg');

  Future<List<Book>> downloadRecords(String account) async =>
      (await customSelect(
            'SELECT book FROM downloads WHERE account = ?',
            variables: [Variable(account)],
          ).get())
          .map((row) => Book(jsonDecode(row.read<String>('book')) as Json))
          .toList();

  Future<Book?> cachedBook(String account, String id) async {
    final row = await customSelect(
      'SELECT book FROM downloads WHERE account = ? AND id = ?',
      variables: [Variable(account), Variable(id)],
    ).getSingleOrNull();
    return row == null
        ? null
        : Book(jsonDecode(row.read<String>('book')) as Json);
  }

  Future<void> cacheBook(String account, Book book) => customStatement(
    'INSERT OR REPLACE INTO downloads (account, id, book) VALUES (?, ?, ?)',
    [account, book.id, jsonEncode(book.json)],
  );

  Future<void> forgetDownload(String account, Book book) => customStatement(
    'DELETE FROM downloads WHERE account = ? AND id = ?',
    [account, book.id],
  );

  Future<Map<String, Json>> states(String account) async {
    final rows = await customSelect(
      'SELECT id, opened, locator, progress, status, progress_clock FROM reading_state WHERE account = ?',
      variables: [Variable(account)],
    ).get();
    return {
      for (final row in rows)
        row.read<String>('id'): {
          if (row.data['opened'] case final int opened) 'lastOpenedAt': opened,
          if (row.data['locator'] case final String locator)
            'locator': jsonDecode(locator),
          if (row.data['progress'] case final num progress)
            'totalProgression': progress,
          if (row.data['status'] case final String status) 'status': status,
          if (row.data['progress_clock'] case final int clock)
            'progressUpdatedAt': clock,
        },
    };
  }

  Future<void> savePosition(
    String account,
    String id,
    Json locator,
    double progress, {
    int? updatedAt,
  }) => customStatement(
    '''
        INSERT INTO reading_state (account, id, locator, progress, progress_clock) VALUES (?, ?, ?, ?, ?)
        ON CONFLICT (account, id) DO UPDATE SET locator = excluded.locator,
          progress = excluded.progress, progress_clock = excluded.progress_clock
      ''',
    [account, id, jsonEncode(locator), progress, updatedAt],
  );

  Future<void> markOpened(String account, String id, int opened) =>
      customStatement(
        '''
        INSERT INTO reading_state (account, id, opened, status) VALUES (?, ?, ?, 'reading')
        ON CONFLICT (account, id) DO UPDATE SET opened = excluded.opened, status = excluded.status
      ''',
        [account, id, opened],
      );

  Future<void> setStatus(String account, String id, String? status) =>
      customStatement(
        '''
        INSERT INTO reading_state (account, id, status) VALUES (?, ?, ?)
        ON CONFLICT (account, id) DO UPDATE SET status = excluded.status
      ''',
        [account, id, status],
      );

  Future<String?> setting(String account, String key) async =>
      (await customSelect(
        'SELECT value FROM settings WHERE account = ? AND key = ?',
        variables: [Variable(account), Variable(key)],
      ).getSingleOrNull())?.read<String>('value');

  /// The settings of one book: its page layout, fit, rotation and so on.
  Future<Map<String, String>> bookSettings(String account, String id) async => {
    for (final row in await customSelect(
      "SELECT key, value FROM settings WHERE account = ? AND instr(key, '.' || ? || '.') > 0",
      variables: [Variable(account), Variable(id)],
    ).get())
      row.read<String>('key'): row.read<String>('value'),
  };

  /// Forgets all that's kept of a book that was only here (B11.3).
  Future<void> forgetBook(String account, String id) => transaction(() async {
    for (final (table, column) in const [
      ('reading_state', 'id'),
      ('reading_marks', 'book_id'),
      ('sync_outbox', 'book_id'),
      ('downloads', 'id'),
    ]) {
      await customStatement(
        'DELETE FROM $table WHERE account = ? AND $column = ?',
        [account, id],
      );
    }
    for (final key in (await bookSettings(account, id)).keys) {
      await customStatement(
        'DELETE FROM settings WHERE account = ? AND key = ?',
        [account, key],
      );
    }
  });

  Future<void> setSetting(String account, String key, String value) =>
      customStatement('INSERT OR REPLACE INTO settings VALUES (?, ?, ?)', [
        account,
        key,
        value,
      ]);

  Future<void> removeSetting(String account, String key) => customStatement(
    'DELETE FROM settings WHERE account = ? AND key = ?',
    [account, key],
  );
}
