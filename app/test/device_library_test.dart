// Books opened without a server (B11.3), and what becomes of them when one is
// signed in to: the file goes in parts (B11.1), then its place and notes.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monterrey/data/api.dart';
import 'package:monterrey/data/device_library.dart';
import 'package:monterrey/data/local_library.dart';
import 'package:monterrey/data/reading_marks.dart';
import 'package:monterrey/data/session.dart';
import 'package:monterrey/data/sync_journal.dart';
import 'package:monterrey/data/uploads.dart';

import 'downloads_test.dart' show FakeTransport;

const _fixtures = '../desktop/core/tests/fixtures';

/// A server that takes uploads the way the real one does.
class _Server {
  _Server(this._http, this.epub) {
    _http.listen((request) => unawaited(_answer(request)));
  }

  static Future<_Server> start(List<int> epub) async =>
      _Server(await HttpServer.bind(InternetAddress.loopbackIPv4, 0), epub);

  final HttpServer _http;
  final List<int> epub;
  String get address => 'http://127.0.0.1:${_http.port}';
  Future<void> close() => _http.close(force: true);

  bool admin = true;
  int partSize = 1000;
  final received = BytesBuilder();
  final names = <String>[];
  final synced = <Map<String, dynamic>>[];

  /// Drops the connection part way through this many parts.
  int drops = 0;

  /// How finishing answers, in turn; then 201.
  final finishes = <(int, Map<String, Object>)>[];

  Future<void> _answer(HttpRequest request) async {
    final path = request.uri.path;
    final body = await request.fold(
      BytesBuilder(),
      (all, part) => all..add(part),
    );
    final response = request.response;
    var status = 200;
    Object answer = const <String, Object>{};
    if (path == '/api/admin/uploads/parts') {
      final asked = jsonDecode(utf8.decode(body.toBytes())) as Map;
      names.add(asked['filename'] as String);
      if (names.length > 1) received.clear();
      answer = {'id': 'u1', 'received': received.length, 'partSize': partSize};
    } else if (path == '/api/admin/uploads/u1' && request.method == 'PATCH') {
      final offset = int.parse(request.headers.value('Upload-Offset')!);
      if (drops > 0) {
        drops--;
        received.add(body.toBytes().sublist(0, 100));
        final socket = await response.detachSocket(writeHeaders: false);
        socket.destroy();
        return;
      }
      if (offset != received.length) {
        status = 409;
      } else {
        received.add(body.toBytes());
      }
      answer = {'id': 'u1', 'received': received.length};
    } else if (path == '/api/admin/uploads/u1') {
      answer = {'id': 'u1', 'received': received.length};
    } else if (path == '/api/admin/uploads/u1/finish') {
      (status, answer) = finishes.isEmpty
          ? (201, {'id': 'server-book'})
          : finishes.removeAt(0);
    } else if (path == '/api/me') {
      answer = {
        'user': {'id': 1, 'username': 'reader', 'isAdmin': admin},
      };
    } else if (path == '/api/books/server-book') {
      answer = {
        'id': 'server-book',
        'title': 'An EPUB 3 Fixture',
        'format': 'epub',
        'pageCount': 3,
        'file': {'size': epub.length},
      };
    } else if (path == '/api/books/server-book/positions') {
      answer = {'positions': <Object>[]};
    } else if (path == '/api/sync' && request.method == 'GET') {
      answer = {'changes': <Object>[], 'nextCursor': 0, 'hasMore': false};
    } else if (request.method != 'GET') {
      synced.add({
        'path': path,
        'body': body.isEmpty ? null : jsonDecode(utf8.decode(body.toBytes())),
      });
    }
    response
      ..statusCode = status
      ..headers.contentType = ContentType.json
      ..write(jsonEncode(answer));
    await response.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => HttpOverrides.global = null);

  late Directory root;
  late LocalLibrary local;
  late DeviceLibrary device;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('monterrey-device');
    local = LocalLibrary(root, NativeDatabase.memory());
    device = DeviceLibrary(local, countPages: (_) async => 7);
  });
  tearDown(() async {
    device.dispose();
    await local.close();
    await root.delete(recursive: true);
  });

  Future<Session> signedIn(_Server server) async {
    FlutterSecureStorage.setMockInitialValues({
      'monterrey.session': jsonEncode({
        'server': server.address,
        'id': 1,
        'username': 'reader',
        'token': 'token',
        'deviceId': 7,
        'deviceName': 'Test device',
      }),
    });
    final session = Session(local, downloadTransport: FakeTransport());
    addTearDown(session.dispose);
    await session.initialize();
    return session;
  }

  const locator = {
    'href': 'OEBPS/ch2.xhtml',
    'type': 'application/xhtml+xml',
    'locations': {'position': 2, 'progression': 0.0},
    'text': {'highlight': 'quoted'},
  };

  /// Opens a book, reads to the second chapter and leaves three marks.
  Future<void> readSome() async {
    final book = await device.add('$_fixtures/epub3.epub', 'My Book.epub');
    await device.markOpened(book);
    await device.savePosition(device.account, book.id, locator, 0.4);
    await device.saveHighlight(book, 'h1', {
      'locator': locator,
      'color': 'paper',
      'note': 'mine',
    });
    await device.savePageNote(device.account, book.id, locator, 'A page note');
    await device.toggleBookmark(device.account, book, locator);
    await local.setSetting(device.account, 'book.${book.id}.rotation', 'left');
  }

  test('a book opened here is kept, once, with its place and notes', () async {
    await readSome();
    await device.add('$_fixtures/epub3.epub', 'Again.epub');
    expect(device.books, hasLength(1));

    // The next time the app starts.
    final again = DeviceLibrary(local);
    addTearDown(again.dispose);
    await again.open();
    final book = again.books.single;
    expect(book.title, 'An EPUB 3 Fixture');
    expect(book.locator, locator);
    expect(book.progress, 0.4);
    expect(book.status, 'reading');
    expect(again.highlights(book.id).single.value['note'], 'mine');
    expect(await again.readingMarks(again.account, book.id), hasLength(2));
    // The reader's way in: no server is asked.
    final ready = await again.downloadBook(await again.detail(book));
    expect(local.download(again.account, ready).existsSync(), isTrue);
    expect((await again.readingResume(ready)).initial['locator'], locator);
    expect(ready.positions, hasLength(3));
  });

  test('comics and PDFs open too, and what isn’t a book says why', () async {
    final comic = await device.add('$_fixtures/ordinary.cbr', 'Comic.cbr');
    expect(comic.format, 'cbz');
    expect(comic.comicPages, hasLength(comic.pageCount));
    expect(await device.cover(comic), isNotNull);
    final pdf = await device.add('$_fixtures/field-guide.pdf', 'Guide.pdf');
    expect(pdf.pageCount, greaterThan(0));
    final text = File('${root.path}/a.txt')..writeAsStringSync('hello');
    await expectLater(device.add(text.path, 'a.txt'), throwsA(isA<AppError>()));
    expect(device.books, hasLength(2));
  });

  test('removing a book takes all that was kept of it', () async {
    await readSome();
    final book = device.books.single;
    await device.remove(book);
    expect(device.books, isEmpty);
    expect(await device.journal.pending(device.account), isEmpty);
    expect(await local.states(device.account), isEmpty);
    expect(await local.bookSettings(device.account, book.id), isEmpty);
    expect(local.download(device.account, book).existsSync(), isFalse);
  });

  test('uploading carries the place and notes over', () async {
    final epub = File('$_fixtures/epub3.epub').readAsBytesSync();
    final server = await _Server.start(epub);
    addTearDown(server.close);
    await readSome();
    final session = await signedIn(server);
    expect(await session.api!.mayUpload(), isTrue);

    server.drops = 1; // the first part's connection is lost
    server.finishes.add((202, {}));
    final book = device.books.single;
    final phases = <UploadPhase>{};
    final upload = device.upload(
      book,
      session.api!,
      onChange: (_, phase) => phases.add(phase),
    );
    final sent = await BookUpload(
      session.api!,
      upload.file,
      upload.name,
      onChange: upload.onChange,
      pause: (_) async {},
    ).run();
    expect(sent, (id: 'server-book', existed: false));
    expect(server.names, ['My Book.epub']);
    expect(server.received.toBytes(), epub);
    expect(phases, UploadPhase.values.toSet());

    final moved = await device.move(book, sent.id, session);
    expect(device.books, isEmpty);
    expect(moved.id, 'server-book');
    expect(session.downloaded(moved), isTrue, reason: 'no second download');
    expect(moved.locator, locator);
    expect(session.highlights('server-book').single.value['note'], 'mine');
    final marks = await session.readingMarks(session.account, 'server-book');
    expect(
      {for (final mark in marks) mark.kind},
      {ReadingMarkKind.bookmark, ReadingMarkKind.pageNote},
    );
    expect(
      await local.setting(session.account, 'book.server-book.rotation'),
      'left',
    );

    await session.syncNow(flushProgress: true);
    expect(await SyncJournal(local).pending(session.account), isEmpty);
    expect(jsonEncode(server.synced), contains('server-book'));
    expect(jsonEncode(server.synced), isNot(contains('device-')));
  });

  test('a book the server has already gets the notes', () async {
    final server = await _Server.start(const []);
    addTearDown(server.close);
    await readSome();
    final session = await signedIn(server);
    // First another book has the name, then the file turns out to be known.
    server.finishes
      ..add((409, {'error': 'a file with that name already exists'}))
      ..add((409, {'error': 'already in the library', 'book': 'server-book'}));
    final book = device.books.single;
    final sent = await device.upload(book, session.api!).run();
    expect(server.names, ['My Book.epub', 'My Book (2).epub']);
    expect(sent, (id: 'server-book', existed: true));
    final moved = await device.move(book, sent.id, session);
    // The server's file isn't this one (its size differs): not a download.
    expect(session.downloaded(moved), isFalse);
    expect(session.highlights('server-book'), hasLength(1));
  });

  test('a refusal is said in words, and the book stays', () async {
    final server = await _Server.start(const []);
    addTearDown(server.close);
    await readSome();
    final session = await signedIn(server);
    server.finishes.add((422, {'error': 'the EPUB has no pages'}));
    await expectLater(
      device.upload(device.books.single, session.api!).run(),
      throwsA(
        isA<AppError>().having(
          (e) => e.message,
          'message',
          'The EPUB has no pages.',
        ),
      ),
    );
    expect(device.books, hasLength(1));
  });
}
