// PAR-3 in the app (backlog A1.3, A1.6): the download queue against a fake
// downloader, the series and storage-limit rules, and home and away addresses.
import 'dart:async';
import 'dart:io';

import 'package:background_downloader/background_downloader.dart';
import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monterrey/data/addresses.dart';
import 'package:monterrey/data/api.dart';
import 'package:monterrey/data/download_policy.dart';
import 'package:monterrey/data/downloads.dart';
import 'package:monterrey/data/local_library.dart';
import 'package:monterrey/data/models.dart';
import 'package:monterrey/data/session.dart';

/// Stands in for background_downloader: records calls, keeps "tracked" records,
/// and lets the test send status and progress updates.
class FakeTransport implements DownloadTransport {
  FakeTransport({this.saved = const []});
  final List<TaskRecord> saved;
  final out = StreamController<TaskUpdate>.broadcast();
  final calls = <String>[];
  final running = <String, DownloadTask>{};

  /// Tasks with a part file the downloader could resume.
  final resumable = <String>{};
  final forgotten = <String>[];
  DownloadTask? lastStarted;

  @override
  Stream<TaskUpdate> get updates => out.stream;
  @override
  Future<void> start() async => calls.add('start');
  @override
  Future<List<TaskRecord>> records() async => saved;
  @override
  Future<List<Task>> active() async => running.values.toList();
  @override
  Future<bool> enqueue(DownloadTask task) async {
    calls.add('enqueue ${task.metaData}');
    running[task.taskId] = lastStarted = task;
    return true;
  }

  @override
  Future<bool> pause(DownloadTask task) async {
    calls.add('pause ${task.metaData}');
    resumable.add(task.taskId);
    return true;
  }

  @override
  Future<bool> resume(DownloadTask task) async {
    if (!resumable.remove(task.taskId)) return false;
    calls.add('resume ${task.metaData}');
    running[task.taskId] = lastStarted = task;
    return true;
  }

  @override
  Future<void> cancel(List<String> taskIds) async {
    for (final id in taskIds) {
      if (running.remove(id) != null) calls.add('cancel $id');
    }
  }

  @override
  Future<void> forget(String taskId) async => forgotten.add(taskId);
  @override
  Future<void> reschedule() async {}

  void status(
    DownloadTask task,
    TaskStatus status, {
    int? code,
    TaskException? exception,
  }) => out.add(TaskStatusUpdate(task, status, exception, null, null, code));
  void progress(DownloadTask task, double amount) =>
      out.add(TaskProgressUpdate(task, amount, 1000));
}

Book book(
  String id, {
  int size = 4,
  String? series,
  double? index,
  String? status,
  int finishedAt = 0,
}) => Book({
  'id': id,
  'title': 'Book $id',
  'format': 'epub',
  'file': {'size': size},
  'series': ?series,
  'seriesIndex': ?index,
  'state': {'status': ?status, 'statusUpdatedAt': finishedAt},
});

Future<void> settle() => Future<void>.delayed(Duration.zero);

/// Waits for the queue's database work to reach [done].
Future<void> until(bool Function() done) async {
  for (var i = 0; i < 200 && !done(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  expect(done(), isTrue);
}

void main() {
  late Directory root;
  late LocalLibrary local;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('monterrey-downloads');
    local = LocalLibrary(root, NativeDatabase.memory());
  });
  tearDown(() async {
    await local.close();
    await root.delete(recursive: true);
  });

  MonterreyApi api(String server, String token) =>
      MonterreyApi(Uri.parse(server), token: token);

  /// Writes the book's file as the downloader would when it completes.
  void arrive(String account, Book b) => local.download(account, b)
    ..parent.createSync(recursive: true)
    ..writeAsBytesSync(List.filled(b.size, 65));

  group('download queue', () {
    test(
      'queues, reports progress, and leaves the queue when complete',
      () async {
        final fake = FakeTransport();
        final downloads = Downloads(local, transport: fake);
        final a = book('a');
        final home = api('http://192.168.1.10:8080', 'one');
        final done = downloads.get(
          'acct',
          a,
          home,
          sessionIsCurrent: () => true,
        );
        await until(() => fake.lastStarted != null);
        final task = fake.lastStarted!;
        expect(fake.calls, ['start', 'enqueue a']);
        expect(task.url, 'http://192.168.1.10:8080/api/books/a/file');
        expect(task.headers['Authorization'], 'Bearer one');
        expect(downloads.item('acct', a)!.state, DownloadState.queued);

        fake.progress(task, 0.5);
        await settle();
        final item = downloads.item('acct', a)!;
        expect(item.state, DownloadState.downloading);
        expect(item.progress, 0.5);
        expect(item.size, 1000);

        arrive('acct', a);
        fake.status(task, TaskStatus.complete);
        await done;
        expect(downloads.item('acct', a), isNull);
        expect(downloads.has('acct', a), isTrue);
        expect(downloads.completed.value, 1);
        expect(fake.forgotten, [task.taskId], reason: 'the record is not kept');
      },
    );

    test('pause and resume carry on from the part, with the new address and sign-in', () async {
      final fake = FakeTransport();
      final downloads = Downloads(local, transport: fake);
      final a = book('a');
      await downloads.queue(
        'acct',
        a,
        api('http://192.168.1.10:8080', 'one'),
        sessionIsCurrent: () => true,
      );
      final task = fake.lastStarted!;
      fake.progress(task, 0.25);
      await settle();
      await downloads.pause(task.taskId);
      expect(downloads.item('acct', a)!.state, DownloadState.paused);
      fake.status(task, TaskStatus.paused);
      await settle();
      expect(downloads.item('acct', a)!.state, DownloadState.paused);
      expect(downloads.item('acct', a)!.progress, 0.25);

      // Away from home, signed in again: the resumed request goes there.
      await downloads.resume(
        task.taskId,
        api('https://books.tail1234.ts.net', 'two'),
      );
      expect(fake.calls.last, 'resume a');
      expect(
        fake.lastStarted!.url,
        'https://books.tail1234.ts.net/api/books/a/file',
      );
      expect(fake.lastStarted!.headers['Authorization'], 'Bearer two');
      expect(downloads.item('acct', a)!.state, DownloadState.queued);
    });

    test(
      'a waiting book paused is kept here, and survives a restart',
      () async {
        final fake = FakeTransport();
        final downloads = Downloads(local, transport: fake);
        final a = book('a');
        await downloads.queue(
          'acct',
          a,
          api('http://192.168.1.10:8080', 'one'),
          sessionIsCurrent: () => true,
        );
        final task = fake.lastStarted!;
        await downloads.pause(task.taskId);
        expect(
          fake.calls,
          contains('cancel ${task.taskId}'),
          reason: 'it leaves the downloader',
        );
        expect(fake.calls, isNot(contains('pause a')));

        final again = Downloads(local, transport: FakeTransport());
        await again.ready;
        final restored = again.items('acct');
        expect(restored.map((i) => (i.bookId, i.state)), [
          ('a', DownloadState.paused),
        ]);
        expect(restored.single.title, 'Book a');
      },
    );

    test(
      'a restart restores the queue from the downloader\'s records',
      () async {
        final home = api('http://192.168.1.10:8080', 'one');
        final fake = FakeTransport();
        final first = Downloads(local, transport: fake);
        for (final id in ['run', 'wait', 'paused', 'failed', 'done']) {
          await first.queue(
            'acct',
            book(id),
            home,
            sessionIsCurrent: () => true,
          );
        }
        final tasks = {for (final t in fake.running.values) t.metaData: t};
        final saved = [
          TaskRecord(tasks['run']!, TaskStatus.running, 0.4, 1000),
          TaskRecord(tasks['wait']!, TaskStatus.enqueued, 0, -1),
          TaskRecord(tasks['paused']!, TaskStatus.paused, 0.7, 1000),
          TaskRecord(tasks['failed']!, TaskStatus.failed, 0.1, 1000),
          TaskRecord(tasks['done']!, TaskStatus.complete, 1, 1000),
        ];
        final restarted = FakeTransport(saved: saved);
        final downloads = Downloads(local, transport: restarted);
        await downloads.ready;
        expect(
          {for (final i in downloads.items('acct')) i.bookId: i.state},
          {
            'run': DownloadState.downloading,
            'wait': DownloadState.queued,
            'paused': DownloadState.paused,
            'failed': DownloadState.failed,
          },
        );
        expect(downloads.item('acct', book('paused'))!.progress, 0.7);
        expect(
          downloads.item('acct', book('failed'))!.error,
          contains('stopped'),
        );
        expect(restarted.forgotten, [tasks['done']!.taskId]);
        expect(
          downloads.items('other'),
          isEmpty,
          reason: 'each account has its own queue',
        );
      },
    );

    test(
      'a failure is kept to try again, and an expired sign-in says so',
      () async {
        final fake = FakeTransport();
        final downloads = Downloads(local, transport: fake);
        final a = book('a');
        final waiting = downloads.get(
          'acct',
          a,
          api('http://192.168.1.10:8080', 'one'),
          sessionIsCurrent: () => true,
        );
        await until(() => fake.lastStarted != null);
        final task = fake.lastStarted!;
        fake.status(task, TaskStatus.failed, code: 401);
        await expectLater(
          waiting,
          throwsA(isA<AppError>().having((e) => e.status, 'status', 401)),
        );
        final item = downloads.item('acct', a)!;
        expect(item.state, DownloadState.failed);
        expect(item.error, 'Your session expired. Sign in again.');

        // Try again: no part to resume, so it starts over.
        await downloads.resume(
          task.taskId,
          api('http://192.168.1.10:8080', 'two'),
        );
        expect(fake.calls.last, 'enqueue a');
        expect(downloads.item('acct', a)!.state, DownloadState.queued);
        expect(downloads.item('acct', a)!.error, isNull);
      },
    );

    test('a full device says so and lists no half book', () async {
      final fake = FakeTransport();
      final downloads = Downloads(local, transport: fake);
      final a = book('a', size: 100);
      final waiting = downloads.get(
        'acct',
        a,
        api('http://192.168.1.10:8080', 'one'),
        sessionIsCurrent: () => true,
      );
      await until(() => fake.lastStarted != null);
      // What the downloader leaves when the disk fills partway.
      local.download('acct', a)
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync(List.filled(40, 65));
      fake.status(
        fake.lastStarted!,
        TaskStatus.failed,
        exception: TaskFileSystemException(
          'Insufficient space to store the file to be downloaded',
        ),
      );
      await expectLater(
        waiting,
        throwsA(
          isA<AppError>().having(
            (e) => e.message,
            'message',
            startsWith('This device doesn’t have room for this book.'),
          ),
        ),
      );
      expect(downloads.item('acct', a)!.state, DownloadState.failed);
      expect(downloads.has('acct', a), isFalse, reason: 'a part is not a book');
    });

    test('cancel takes the book out of the queue', () async {
      final fake = FakeTransport();
      final downloads = Downloads(local, transport: fake);
      final a = book('a');
      final waiting = downloads.get(
        'acct',
        a,
        api('http://192.168.1.10:8080', 'one'),
        sessionIsCurrent: () => true,
      );
      await until(() => fake.lastStarted != null);
      final task = fake.lastStarted!;
      await downloads.cancel(task.taskId);
      await expectLater(waiting, throwsA(isA<AppError>()));
      expect(downloads.items('acct'), isEmpty);
      expect(fake.calls, contains('cancel ${task.taskId}'));
      expect(fake.forgotten, contains(task.taskId));
    });

    test('a session that expires pauses its queue', () async {
      final fake = FakeTransport();
      final downloads = Downloads(local, transport: fake);
      await downloads.queue(
        'acct',
        book('a'),
        api('http://192.168.1.10:8080', 'one'),
        sessionIsCurrent: () => true,
      );
      await downloads.cancelAccount('acct');
      expect(downloads.item('acct', book('a'))!.state, DownloadState.paused);
      expect(fake.running, isEmpty);
      await downloads.clearAccount('acct');
      expect(downloads.items('acct'), isEmpty);
    });
  });

  group('series and storage limit', () {
    test(
      'next in series: later numbers, same series, not finished or here',
      () {
        final current = book('s1', series: 'Saga', index: 1);
        final picked = nextInSeries(current, [
          book('s6', series: 'Saga', index: 6),
          book('s3', series: 'Saga', index: 3, status: 'finished'),
          book('s2', series: 'Saga', index: 2),
          book('s4', series: 'saga', index: 4),
          book('s5', series: 'Saga', index: 5),
          book('s0', series: 'Saga', index: 0.5),
          book('o2', series: 'Other', index: 2),
          book('x'),
          book('s2', series: 'Saga', index: 2),
        ], skip: (b) => b.id == 's4');
        expect(picked.map((b) => b.id), ['s2', 's5', 's6']);
        expect(
          nextInSeries(book('x'), [book('s2', series: 'Saga', index: 2)]),
          isEmpty,
        );
      },
    );

    test('the limit removes finished books, oldest finished first, never unfinished ones', () {
      final books = [
        book('new', size: 30, status: 'finished', finishedAt: 300),
        book('reading', size: 50, status: 'reading'),
        book('old', size: 20, status: 'finished', finishedAt: 100),
        book('mid', size: 10, status: 'finished', finishedAt: 200),
      ];
      expect(overLimit(books, 0), isEmpty, reason: 'no limit');
      expect(overLimit(books, 200), isEmpty);
      expect(overLimit(books, 90).map((b) => b.id), ['old']);
      expect(overLimit(books, 85).map((b) => b.id), ['old', 'mid']);
      expect(overLimit(books, 70).map((b) => b.id), ['old', 'mid', 'new']);
      expect(overLimit(books, 1).map((b) => b.id), [
        'old',
        'mid',
        'new',
      ], reason: 'the unfinished book stays, over the limit');
      expect(finishedFirst(books).map((b) => b.id), ['old', 'mid', 'new']);
    });
  });

  group('home and away addresses', () {
    test(
      'the first address to answer wins; none answering gives null',
      () async {
        Future<bool> slowDead(Uri _) =>
            Future.delayed(const Duration(milliseconds: 50), () => false);
        Future<bool> alive(Uri _) async => true;
        final home = Uri.parse('http://192.168.1.10:8080');
        final away = Uri.parse('https://books.tail1234.ts.net');
        expect(
          await firstAnswering([
            home,
            away,
          ], (u) => u == home ? slowDead(u) : alive(u)),
          away,
        );
        expect(
          await firstAnswering(
            [home, away],
            (u) => u == home
                ? alive(u)
                : Future.delayed(const Duration(milliseconds: 50), () => true),
          ),
          home,
        );
        expect(await firstAnswering([home, away], slowDead), isNull);
        expect(
          await firstAnswering([
            home,
            away,
          ], (_) => Future.error(StateError('x'))),
          isNull,
        );
      },
    );

    test('/healthz must answer ok', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) {
        request.response.write(request.uri.path == '/healthz' ? 'ok' : 'nope');
        request.response.close();
      });
      final other = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      other.listen((request) {
        request.response.write('hello');
        request.response.close();
      });
      final closed = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final dead = closed.port;
      await closed.close();
      expect(
        await answersHealthz(Uri.parse('http://127.0.0.1:${server.port}')),
        isTrue,
      );
      expect(
        await answersHealthz(Uri.parse('http://127.0.0.1:${other.port}')),
        isFalse,
      );
      expect(
        await answersHealthz(
          Uri.parse('http://127.0.0.1:$dead'),
          timeout: const Duration(seconds: 1),
        ),
        isFalse,
      );
      await server.close(force: true);
      await other.close(force: true);
    });

    test(
      'the session uses away when home does not answer, and home again after',
      () async {
        FlutterSecureStorage.setMockInitialValues({});
        final session = Session(local, downloadTransport: FakeTransport());
        addTearDown(session.dispose);
        final home = Uri.parse('http://192.168.1.10:8080');
        session.server = home;
        session.active = home;
        var homeUp = false;
        session.healthy = (u) async => u == home ? homeUp : true;

        await expectLater(
          session.setAway('192.168.1.10:8080'),
          throwsA(isA<AppError>()),
        );
        await session.setAway('100.100.1.2:8080');
        expect(session.away, Uri.parse('http://100.100.1.2:8080'));
        expect(session.active, session.away);
        expect(session.usingAway, isTrue);

        homeUp = true;
        session.healthy = (u) async => u == home
            ? true
            : Future.delayed(const Duration(milliseconds: 30), () => true);
        await session.chooseAddress();
        expect(
          session.usingAway,
          isTrue,
          reason: 'checked within 5 minutes: not asked again',
        );
        await session.chooseAddress(force: true);
        expect(session.active, home);

        await session.setAway('');
        expect(session.away, isNull);
        expect(session.active, home);
      },
    );
  });
}
