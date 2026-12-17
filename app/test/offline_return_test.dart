import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monterrey/data/local_library.dart';
import 'package:monterrey/data/models.dart';
import 'package:monterrey/data/session.dart';
import 'package:monterrey/data/sync_journal.dart';

import 'downloads_test.dart' show FakeTransport;

/// A device away for a week whose sign-in was revoked meanwhile (backlog-v1.md
/// L7.4): it asks to sign in again, keeps its downloads, then sends everything
/// it wrote offline.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // The binding blocks the network; this test talks to its own local server.
  setUp(() => HttpOverrides.global = null);

  test('a week offline and a revoked sign-in lose nothing', () async {
    final requests = <String>[];
    var accepted = 'Bearer old-token';
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      final body = await utf8.decoder.bind(request).join();
      final auth = request.headers.value(HttpHeaders.authorizationHeader);
      final path = request.uri.path;
      final response = request.response;
      if (path == '/healthz') {
        response.write('ok');
      } else {
        response.headers.contentType = ContentType.json;
        if (path == '/api/auth/login') {
          expect(jsonDecode(body)['password'], 'secret');
          accepted = 'Bearer new-token';
          response.write(
            jsonEncode({
              'user': {'id': 1, 'username': 'reader'},
              'token': 'new-token',
              'device': {'id': 8, 'name': 'Test device'},
            }),
          );
        } else if (auth != accepted) {
          response.statusCode = 401;
          response.write(jsonEncode({'error': 'unauthorized'}));
        } else {
          requests.add('${request.method} $path');
          response.write(
            jsonEncode(switch (path) {
              '/api/sync' => {'changes': [], 'nextCursor': 0, 'hasMore': false},
              _ => <String, Object>{},
            }),
          );
        }
      }
      await response.close();
    });
    final address = 'http://127.0.0.1:${server.port}';

    final root = await Directory.systemTemp.createTemp('monterrey-offline');
    addTearDown(() => root.delete(recursive: true));
    final local = LocalLibrary(root, NativeDatabase.memory());
    addTearDown(local.close);
    FlutterSecureStorage.setMockInitialValues({
      'monterrey.session': jsonEncode({
        'server': address,
        'id': 1,
        'username': 'reader',
        'token': 'old-token',
        'deviceId': 7,
      }),
    });
    final session = Session(local, downloadTransport: FakeTransport());
    addTearDown(session.dispose);
    // Written a week ago and retried all week: nothing in the queue expires.
    final weekAgo = DateTime.now()
        .subtract(const Duration(days: 7))
        .millisecondsSinceEpoch;
    final account = storageKey('$address|1');
    final journal = SyncJournal(local);
    final locator = {'href': 'ch2.xhtml', 'type': 'application/xhtml+xml'};
    for (final record in [
      SyncRecord(SyncKind.progress, 'b1', '', weekAgo, {
        'locator': locator,
        'totalProgression': 0.4,
      }),
      SyncRecord(SyncKind.highlight, 'b1', 'h1', weekAgo + 1, {
        'locator': locator,
        'color': 'yellow',
        'note': 'written on the train',
      }),
      SyncRecord(SyncKind.mark, 'b1', 'm1', weekAgo + 2, {
        'kind': 'bookmark',
        'locator': locator,
        'note': '',
      }),
    ]) {
      await journal.enqueue(account, record);
      for (var i = 0; i < 40; i++) {
        await journal.defer(account, record, weekAgo); // a failed attempt
      }
    }
    final book = Book({
      'id': 'b1',
      'title': 'Kept',
      'format': 'epub',
      'file': {'size': 4},
    });
    await local.cacheBook(account, book);
    local.download(account, book)
      ..createSync(recursive: true)
      ..writeAsStringSync('epub');

    await session.initialize();
    expect(session.account, account);
    expect(session.downloaded(book), isTrue);

    // The server revoked this device while it was away.
    accepted = 'Bearer someone-else';
    await session.syncNow(flushProgress: true);
    await _until(() => !session.authenticated, 'expired');
    expect(session.signedOutReason, contains('Sign in again'));
    expect(await journal.pending(account), hasLength(3));
    expect(session.downloaded(book), isTrue, reason: 'downloads stay');
    expect(local.download(account, book).existsSync(), isTrue);

    await session.signIn('reader', 'secret');
    expect(session.signedOutReason, isNull);
    await _until(() => requests.contains('GET /api/sync'), 'pulled');
    await _until(() async => (await journal.pending(account)).isEmpty, 'sent');
    expect(
      requests,
      containsAll([
        'PUT /api/books/b1/progress',
        'PUT /api/books/b1/highlights/h1',
        'PUT /api/books/b1/marks/m1',
      ]),
    );
    expect(session.downloaded(book), isTrue);
  });

  // Two devices that read the same book offline: the server keeps the newer
  // place and the other device is asked Jump or Stay (sync_test.dart). Staying
  // must then win, even when this device's clock is behind the other's.
  test('staying puts this place after the other device\'s', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final local = LocalLibrary(Directory.systemTemp, NativeDatabase.memory());
    addTearDown(local.close);
    final session = Session(local, downloadTransport: FakeTransport());
    addTearDown(session.dispose);
    final otherDevice = DateTime.now()
        .add(const Duration(hours: 3))
        .millisecondsSinceEpoch;
    await session.savePosition(
      'account',
      'b1',
      {'href': 'ch1.xhtml'},
      0.2,
      after: otherDevice,
    );
    final sent = await SyncJournal(local).pending('account');
    expect(sent.single.updatedAt, greaterThan(otherDevice));
    expect(sent.single.value['totalProgression'], 0.2);
  });
}

Future<void> _until(FutureOr<bool> Function() done, [String label = ""]) async {
  for (var i = 0; i < 200; i++) {
    if (await done()) return;
    await Future<void>.delayed(const Duration(milliseconds: 25));
  }
  fail("timed out at '$label'");
}
