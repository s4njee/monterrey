// The books opened on this device without a server (backlog B11.3). They are
// kept as a downloaded book is, under an account of their own that never syncs,
// so the reader, their places, highlights and notes work as they do for any
// other. Uploading one moves all of that to the server's copy.
import 'dart:async';
import 'dart:io';

import 'package:background_downloader/background_downloader.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_readium/flutter_readium.dart' show FlutterReadium;

import 'api.dart';
import 'book_file.dart';
import 'downloads.dart';
import 'local_library.dart';
import 'models.dart';
import 'session.dart';
import 'uploads.dart';

class DeviceLibrary extends Session {
  DeviceLibrary(super.local, {this.countPages = _askReader})
    : super(downloadTransport: _NoDownloads());

  /// Counts a PDF's pages with what will show it; throws when it can't open.
  final Future<int> Function(String path) countPages;

  @override
  String get account => storageKey('this device');

  List<Book> _books = const [];

  /// The shelf, last opened or added first.
  List<Book> get books =>
      [for (final book in _books) withLocalState(book)]
        ..sort((a, b) => _touched(b).compareTo(_touched(a)));

  static int _touched(Book book) => book.opened > 0
      ? book.opened
      : (book.json['addedAt'] as num?)?.toInt() ?? 0;

  Future<void>? _opening;

  /// Reads the shelf; safe to call often.
  Future<void> open() => _opening ??= () async {
    try {
      await loadAccount();
      _books = await offlineBooks();
      ready = true;
      notifyListeners();
    } catch (_) {
      _opening = null;
      rethrow;
    }
  }();

  /// The reader's own settings to begin with, for someone already signed in.
  Future<void> adoptLook(Session from) async {
    await open();
    if (await local.setting(account, 'reading') == null) {
      await setReading(from.reading);
    }
    if (accent != from.accent) await setAccent(from.accent);
  }

  @override
  Future<Book> detail(Book summary) async =>
      withLocalState(await local.cachedBook(account, summary.id) ?? summary);

  /// Puts the file at [path], called [name] where it came from, on the shelf.
  /// The same file opened again is the book that's there.
  Future<Book> add(String path, String name) async {
    await open();
    final digest = await sha256.bind(File(path).openRead()).first;
    final id = 'device-${digest.toString().substring(0, 32)}';
    final known = _books.where((book) => book.id == id).firstOrNull;
    if (known != null) return withLocalState(known);

    final workspace = await Directory.systemTemp.createTemp('cafe-open');
    try {
      final read = await readBookFile(path, name, workspace: workspace.path);
      var pages = read.json['pageCount'] as int;
      if (read.unsure) {
        try {
          pages = await countPages(path);
        } catch (_) {
          throw const AppError(
            'This PDF could not be opened. It may be damaged, or locked with '
            'a password.',
          );
        }
      }
      if (pages < 1) throw const AppError('There are no pages in this file.');
      final source = File(read.repacked ?? path);
      final coverPath = 'device/$id';
      final book = Book({
        ...read.json,
        'id': id,
        'pageCount': pages,
        'addedAt': DateTime.now().millisecondsSinceEpoch ~/ 1000,
        'file': {'name': name, 'size': await source.length()},
        if (read.cover != null)
          'cover': {'small': coverPath, 'medium': coverPath},
      });
      if (read.cover case final cover?) {
        final file = local.cover(account, coverPath);
        await file.parent.create(recursive: true);
        await file.writeAsBytes(cover, flush: true);
      }
      final kept = local.download(account, book);
      await kept.parent.create(recursive: true);
      final partial = await source.copy('${kept.path}.tmp');
      await partial.rename(kept.path);
      await local.cacheBook(account, book);
      await _reload();
      return withLocalState(book);
    } on FileSystemException {
      throw const AppError(
        'This book could not be kept. Check that this device has free space, '
        'then try again.',
      );
    } finally {
      await workspace.delete(recursive: true).catchError((_) => workspace);
    }
  }

  Future<void> _reload() async {
    await loadAccount();
    _books = await offlineBooks();
    notifyListeners();
  }

  /// Takes a book off this device, with its place and notes.
  Future<void> remove(Book book) async {
    await downloads.remove(account, book);
    await local.forgetBook(account, book.id);
    if (book.cover() case final path?) {
      final file = local.cover(account, path);
      if (await file.exists()) await file.delete();
    }
    await _reload();
  }

  /// Prepares [book] for the server of [to].
  BookUpload upload(
    Book book,
    MonterreyApi to, {
    void Function(double, UploadPhase)? onChange,
  }) {
    final name = book.file['name'] as String? ?? book.title;
    final dot = name.lastIndexOf('.');
    final base = (dot > 0 ? name.substring(0, dot) : name).trim();
    return BookUpload(
      to,
      local.download(account, book),
      '${base.isEmpty ? 'Book' : base}.${book.format}',
      onChange: onChange,
    );
  }

  /// Moves [book], uploaded as [id], to the library of [to]: its place, notes
  /// and highlights go to the server and its file becomes a download. Only
  /// then does it leave this shelf.
  Future<Book> move(Book book, String id, Session to) async {
    final moved = await to.adoptUpload(
      id,
      local.download(account, book),
      notes: [
        for (final record in await journal.pending(account))
          if (record.bookId == book.id) record,
      ],
      state: (await local.states(account))[book.id] ?? const {},
      settings: {
        for (final MapEntry(:key, :value) in (await local.bookSettings(
          account,
          book.id,
        )).entries)
          key.replaceAll(book.id, id): value,
      },
    );
    await remove(book);
    return moved;
  }

  static Future<int> _askReader(String path) async =>
      (await FlutterReadium().loadPublication(path)).metadata.numberOfPages ??
      0;
}

/// Nothing is ever downloaded to this shelf.
class _NoDownloads implements DownloadTransport {
  @override
  Stream<TaskUpdate> get updates => const Stream.empty();
  @override
  Future<void> start() async {}
  @override
  Future<List<TaskRecord>> records() async => const [];
  @override
  Future<List<Task>> active() async => const [];
  @override
  Future<bool> enqueue(DownloadTask task) async => false;
  @override
  Future<bool> pause(DownloadTask task) async => false;
  @override
  Future<bool> resume(DownloadTask task) async => false;
  @override
  Future<void> cancel(List<String> taskIds) async {}
  @override
  Future<void> forget(String taskId) async {}
  @override
  Future<void> reschedule() async {}
}
