// "Keep the next few ready" (backlog B12.4): which books it wants, and that it
// queues them on Wi-Fi within the storage limit.
import 'dart:async';
import 'dart:io';

import 'package:background_downloader/background_downloader.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monterrey/data/api.dart';
import 'package:monterrey/data/downloads.dart';
import 'package:monterrey/data/filters.dart';
import 'package:monterrey/data/keep_ready.dart';
import 'package:monterrey/data/local_library.dart';
import 'package:monterrey/data/models.dart';
import 'package:monterrey/data/personal.dart';
import 'package:monterrey/data/series.dart';
import 'package:monterrey/data/session.dart';

Book _book(int n, {String status = '', int opened = 0}) => Book({
  'id': 'b$n',
  'title': 'Saga $n',
  'format': 'epub',
  'series': 'Saga',
  'seriesId': 's',
  'seriesIndex': n,
  'file': {'size': 10},
  'state': {'status': status, 'lastOpenedAt': opened == 0 ? null : opened},
});

class _Transport implements DownloadTransport {
  final started = <DownloadTask>[];
  final out = StreamController<TaskUpdate>.broadcast();

  @override
  Stream<TaskUpdate> get updates => out.stream;
  @override
  Future<void> start() async {}
  @override
  Future<List<TaskRecord>> records() async => const [];
  @override
  Future<List<Task>> active() async => const [];
  @override
  Future<bool> enqueue(DownloadTask task) async {
    started.add(task);
    return true;
  }

  @override
  Future<bool> pause(DownloadTask task) async => true;
  @override
  Future<bool> resume(DownloadTask task) async => false;
  @override
  Future<void> cancel(List<String> taskIds) async {}
  @override
  Future<void> forget(String taskId) async {}
  @override
  Future<void> reschedule() async {}
}

class _Api extends MonterreyApi {
  _Api() : super(Uri.parse('http://127.0.0.1:9'));
  final all = [for (var n = 1; n <= 8; n++) _book(n)];
  bool offline = false;
  bool gone = false;
  Json? asked;

  void _answer() {
    if (offline) throw const AppError('Offline', unreachable: true);
    if (gone) throw const AppError('Not found', status: 404);
  }

  @override
  Future<SeriesDetail> seriesDetail(String id) async {
    _answer();
    return seriesFrom(all, 'Books', 'books');
  }

  @override
  Future<ReadingList> list(String id) async {
    _answer();
    return ReadingList({
      'id': id,
      'name': 'Best of',
      'items': [
        for (final book in all.reversed) {'bookId': book.id, 'book': book.json},
        {'series': 'Lost', 'number': '9'},
      ],
    });
  }

  @override
  Future<Json> books({
    String? status,
    String sort = 'recent',
    String? query,
    String? cursor,
    int? library,
    String decade = '',
    int? year,
    BookFilters filters = const BookFilters(),
  }) async {
    _answer();
    asked = {'status': status, 'sort': sort, ...filters.query};
    return {
      'items': [for (final book in all) book.json],
    };
  }

  @override
  Future<Book> detail(String id) async => all.firstWhere((b) => b.id == id);
  @override
  Future<Json> positions(String id) async => {'positions': <Json>[]};
}

class _Session extends Session {
  _Session(super.local, this.transport) : super(downloadTransport: transport) {
    api = _Api();
  }
  final _Transport transport;
  Future<void> reload() => loadAccount();
  _Api get fake => api! as _Api;
  List<String> get queued => [
    for (final task in transport.started) task.metaData,
  ];

  /// Finishes a queued download as the downloader would.
  void arrive(String id) {
    final task = transport.started.lastWhere((t) => t.metaData == id);
    local.download(account, _book(int.parse(id.substring(1))))
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync(List.filled(10, 65));
    transport.out.add(TaskStatusUpdate(task, TaskStatus.complete));
  }

  @override
  Future<bool> syncNow({bool flushProgress = false}) async => true;
  @override
  Future<File?> cover(Book book, {bool large = false}) async => null;
}

Future<void> _until(bool Function() done, String what) async {
  for (var i = 0; i < 200 && !done(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  expect(done(), isTrue, reason: what);
}

void main() {
  group('what is kept ready', () {
    List<String> ids(List<Book> books, [ReadyKind kind = ReadyKind.series]) => [
      for (final book in booksToKeepReady(books, kind)) book.id,
    ];

    test('the next three of a series nobody started', () {
      expect(ids([for (var n = 1; n <= 5; n++) _book(n)]), ['b1', 'b2', 'b3']);
    });

    test('three besides the one being read, and none that are done', () {
      expect(
        ids([
          _book(1, status: 'finished', opened: 5),
          _book(2, status: 'reading', opened: 9),
          _book(3, status: 'stopped'),
          for (var n = 4; n <= 8; n++) _book(n),
        ]),
        ['b2', 'b4', 'b5', 'b6'],
      );
    });

    test(
      'a series goes on from the last one opened; a list from its start',
      () {
        final books = [
          _book(1),
          _book(2, status: 'finished', opened: 5),
          for (var n = 3; n <= 6; n++) _book(n),
        ];
        expect(ids(books), ['b3', 'b4', 'b5']);
        expect(ids(books, ReadyKind.list), ['b1', 'b3', 'b4']);
      },
    );

    test('nothing once all are read', () {
      expect(ids([_book(1, status: 'finished', opened: 1)]), isEmpty);
      expect(ids(const []), isEmpty);
    });
  });

  group('keeping them', () {
    const saga = ReadySource(ReadyKind.series, 's', 'Saga');
    late Directory root;
    late _Session session;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('monterrey-ready');
      session = _Session(
        LocalLibrary(root, NativeDatabase.memory()),
        _Transport(),
      );
    });
    tearDown(() async {
      await session.keepReady();
      await session.local.close();
      await root.delete(recursive: true);
    });

    test('waits for Wi-Fi, and the next comes as one is finished', () async {
      await session.setKeepsReady(saga, true);
      expect(session.queued, ['b1', 'b2', 'b3']);
      expect(session.transport.started.every((t) => t.requiresWiFi), isTrue);

      session.arrive('b1');
      await _until(() => session.downloaded(_book(1)), 'b1 is here');
      await session.setStatus(_book(1), 'finished');
      await _until(() => session.queued.length == 4, 'b4 is queued');
      expect(session.queued.last, 'b4');
    });

    test('stops at the storage limit', () async {
      session.storageLimit = 25;
      await session.setKeepsReady(saga, true);
      expect(session.queued, ['b1', 'b2']);
      await session.setStorageLimit(0);
      await _until(() => session.queued.length == 3, 'there is room again');
    });

    test('a book taken off the device by hand stays off', () async {
      await session.setKeepsReady(saga, true);
      await session.cancelDownload(
        session.downloads.item(session.account, _book(2))!,
      );
      await session.keepReady();
      expect(session.queued, ['b1', 'b2', 'b3']);
      // Asked for by hand, it comes.
      await session.queueDownload(_book(2));
      expect(session.queued.last, 'b2');
    });

    test('turned off, nothing more comes', () async {
      await session.setKeepsReady(saga, true);
      await session.setKeepsReady(saga, false);
      await session.setStatus(_book(1), 'finished');
      await session.keepReady();
      expect(session.queued, hasLength(3));
      expect(await session.local.setting(session.account, 'keepReady'), '[]');
    });

    test('is remembered, and forgets a series that has gone', () async {
      session.fake.offline = true;
      await session.setKeepsReady(saga, true);
      expect(session.queued, isEmpty);
      await session.reload();
      expect(session.readySources.single.name, 'Saga');
      session.fake
        ..offline = false
        ..gone = true;
      await session.keepReady();
      expect(session.readySources, isEmpty);
    });

    test('a series that is private stays kept, unnamed while locked', () async {
      await session.setKeepsReady(saga, true);
      session.private
        ..on = true
        ..notifyListeners();
      expect(session.readySources, isEmpty);
      // The server says the same of it as of one that has gone.
      session.fake.gone = true;
      await session.keepReady();
      expect(session.keepsReady(saga), isTrue);
      expect(session.readySources, isEmpty);
      session.private.on = false;
      expect(session.readySources.single.name, 'Saga');
    });

    test('a list in its own order, a collection by series', () async {
      await session.setKeepsReady(
        const ReadySource(ReadyKind.list, 'l', 'Best of'),
        true,
      );
      expect(session.queued, ['b8', 'b7', 'b6']);
      for (final n in [3, 1, 2]) {
        await session.setCollection(_book(n), 'Shelf', remove: false);
      }
      await session.setKeepsReady(
        const ReadySource(ReadyKind.collection, 'Shelf', 'Shelf'),
        true,
      );
      expect(session.queued.skip(3), ['b1', 'b2', 'b3']);
    });

    test('a shelf, in series order with its filters', () async {
      await session.setKeepsReady(
        const ReadySource(ReadyKind.shelf, 'status=unread&genre=Space', 'S'),
        true,
      );
      expect(session.queued, ['b1', 'b2', 'b3']);
      expect(session.fake.asked, {
        'status': 'unread',
        'sort': 'grouped',
        'genre': ['Space'],
      });
    });
  });
}
