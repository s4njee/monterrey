import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monterrey/data/api.dart';
import 'package:monterrey/data/device_lock.dart';
import 'package:monterrey/data/local_library.dart';
import 'package:monterrey/data/models.dart';
import 'package:monterrey/data/personal.dart';
import 'package:monterrey/data/private_shelves.dart';
import 'package:monterrey/data/session.dart';
import 'package:monterrey/data/sync_journal.dart';
import 'package:monterrey/pages/lock_screen.dart';
import 'package:monterrey/pages/private_page.dart';
import 'package:monterrey/theme/paper_theme.dart';

import 'downloads_test.dart' show FakeTransport;

/// Private shelves and the app lock (backlog B14.10).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => HttpOverrides.global = null);

  Book book(String id, {int library = 1}) => Book({
    'id': id,
    'title': 'Title of $id',
    'format': 'epub',
    'libraryId': library,
    'file': {'size': 4},
  });

  Future<(Session, _Server)> signedIn() async {
    final server = await _Server.start();
    addTearDown(server.stop);
    final root = await Directory.systemTemp.createTemp('monterrey-private');
    addTearDown(() => root.delete(recursive: true));
    final local = LocalLibrary(root, NativeDatabase.memory());
    addTearDown(local.close);
    FlutterSecureStorage.setMockInitialValues({
      'monterrey.session': jsonEncode({
        'server': server.address,
        'id': 1,
        'username': 'reader',
        'token': 'token',
        'deviceId': 7,
      }),
    });
    final session = Session(local, downloadTransport: FakeTransport());
    addTearDown(session.dispose);
    final account = storageKey('${server.address}|1');
    for (final one in [
      book('hush'),
      book('loud'),
      book('shelved', library: 2),
    ]) {
      await local.cacheBook(account, one);
      local.download(account, one)
        ..createSync(recursive: true)
        ..writeAsStringSync('epub');
      await SyncJournal(local).enqueue(
        account,
        SyncRecord(SyncKind.highlight, one.id, 'h-${one.id}', 5, {
          'locator': {'href': 'a'},
        }),
      );
    }
    await local.setSetting(
      account,
      'libraries',
      jsonEncode([
        {'id': 1, 'name': 'Books'},
        {'id': 2, 'name': 'Quiet'},
      ]),
    );
    await session.initialize();
    await session.keepList(
      ReadingList({
        'id': 'l1',
        'items': [
          {'bookId': 'hush', 'series': 'Hush', 'number': '1'},
          {
            'bookId': 'shelved',
            'series': '',
            'book': book('shelved', library: 2).json,
          },
          {'bookId': 'loud', 'series': '', 'book': book('loud').json},
        ],
      }),
    );
    return (session, server);
  }

  Future<List<String>> listed(Session session) async =>
      [for (final b in await session.offlineBooks()) b.id]..sort();

  Future<AppError> refused(Future<void> Function() work) async {
    try {
      await work();
    } on AppError catch (error) {
      return error;
    }
    fail('it was allowed');
  }

  test('hides what the device keeps until the PIN, offline too', () async {
    final (session, server) = await signedIn();
    final shelves = session.private;
    expect(await listed(session), ['hush', 'loud', 'shelved']);

    await shelves.setPin('2468');
    await shelves.mark(true, books: [book('hush')], libraries: [2]);
    expect(shelves.unlocked, isTrue);
    expect(await listed(session), ['hush', 'loud', 'shelved']);

    await shelves.lock();
    expect(server.unlocked, isFalse, reason: 'locked there too');
    expect(await listed(session), ['loud']);
    expect((await session.allNotes()).keys, ['loud']);
    expect((await session.savedLibraries()).map((l) => l.name), ['Books']);
    final list = await session.savedList('l1');
    expect(
      [for (final entry in list!.items) entry.json['series']],
      [privateEntry, privateEntry, ''],
    );
    expect(jsonEncode(list.json), isNot(contains('Hush')));
    // Storage counts every download, seen or not.
    expect(session.downloaded(book('hush')), isTrue);

    expect((await refused(() => shelves.unlock(pin: '0000'))).message, 'No.');
    expect(await listed(session), ['loud']);

    // Offline, against the PIN this device took before.
    await server.stop();
    expect((await refused(() => shelves.unlock(pin: '0000'))).status, isNull);
    expect(shelves.unlocked, isFalse);
    await refused(() => shelves.unlock(password: 'whatever'));
    await shelves.unlock(pin: '2468');
    expect(await listed(session), ['hush', 'loud', 'shelved']);
  });

  test('starts locked, and follows the server\'s lock', () async {
    final (session, server) = await signedIn();
    final shelves = session.private;
    await shelves.setPin('2468');
    await shelves.mark(true, books: [book('hush')]);
    // Opened again: the server still has it unlocked.
    await shelves.load();
    expect(await listed(session), ['loud', 'shelved']);
    expect(server.unlocked, isTrue);
    await shelves.refresh();
    expect(server.unlocked, isFalse);

    // The server's lock closed by itself, after a while without use.
    await shelves.unlock(pin: '2468');
    server.unlocked = false;
    await shelves.refresh();
    expect(shelves.unlocked, isFalse);

    // Turned off on another device.
    server.pin = null;
    await shelves.refresh();
    expect(shelves.on, isFalse);
    expect(await listed(session), ['hush', 'loud', 'shelved']);
  });

  test('a listing is kept only while the shelves are locked', () async {
    final (session, server) = await signedIn();
    final shelves = session.private;
    final listings = session.listings;
    listings.save('all', {'n': 1});
    await shelves.setPin('2468');
    await shelves.mark(true, books: [book('hush')]);
    // What was kept before has the book that's private now.
    expect(await listings.find('all'), isNull);
    listings.save('all', {'n': 2});
    await listings.settled();
    expect(await listings.find('all'), isNull, reason: 'unlocked');

    final locking = shelves.lock();
    listings.save('all', {'n': 3});
    expect(listings.now('all'), isNull, reason: 'not locked there yet');
    await locking;
    await shelves.agree();
    expect(server.unlocked, isFalse);
    listings.save('all', {'n': 4});
    expect(listings.now('all'), {'n': 4});

    // Opened again, with the server still unlocked.
    server.unlocked = true;
    await shelves.load();
    listings.save('all', {'n': 5});
    expect(listings.now('all'), {'n': 4});
    await shelves.agree();
    expect(server.unlocked, isFalse);

    // The book left open isn't opened again either.
    await session.keepOpen(session.account, book('hush'));
    expect(await session.takeOpen(), isNull);
    await session.keepOpen(session.account, book('loud'));
    expect((await session.takeOpen())?.book.id, 'loud');
  });

  test('a face or fingerprint stands in for the PIN when asked to', () async {
    final (session, server) = await signedIn();
    final shelves = session.private;
    final device = shelves.device = _Device();
    await shelves.setPin('2468');
    await shelves.lock();
    expect(await shelves.unlockWithDevice(), isFalse);
    expect(device.asked, 0, reason: 'it was never turned on');
    await shelves.setBiometric(true);
    device.answer = false;
    expect(await shelves.unlockWithDevice(), isFalse);
    device.answer = true;
    expect(await shelves.unlockWithDevice(), isTrue);
    expect(shelves.unlocked, isTrue);
    // A PIN changed elsewhere is asked for again.
    await shelves.lock();
    server.pin = '1357';
    expect(await shelves.unlockWithDevice(), isFalse);
    final before = device.asked;
    expect(await shelves.unlockWithDevice(), isFalse);
    expect(device.asked, before);
  });

  testWidgets('asks for the PIN, or the password when it is forgotten', (
    tester,
  ) async {
    final given = <(String?, String?)>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: buildPaperTheme(PaperTheme.day),
        home: PinDialog(
          title: 'Unlock',
          action: 'Unlock it',
          act: ({pin, password}) async {
            given.add((pin, password));
            throw const AppError('That PIN isn’t right.');
          },
        ),
      ),
    );
    await tester.enterText(find.byType(TextField), '1111');
    await tester.tap(find.text('Unlock it'));
    await tester.pumpAndSettle();
    expect(find.text('That PIN isn’t right.'), findsOneWidget);
    await tester.tap(find.text('Forgot the PIN?'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'long password');
    await tester.tap(find.text('Unlock it'));
    await tester.pumpAndSettle();
    expect(given, [('1111', null), (null, 'long password')]);
  });

  testWidgets('covers the app until the device says it is you', (tester) async {
    final local = LocalLibrary(Directory.systemTemp, NativeDatabase.memory());
    addTearDown(local.close);
    final device = _Device()..answer = false;
    final lock = AppLock(local, device: device);
    addTearDown(lock.dispose);
    await tester.runAsync(() => local.setSetting('', 'appLock', 'true'));
    await tester.runAsync(lock.load);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildPaperTheme(PaperTheme.day),
        builder: (_, child) => LockScreen(lock: lock, child: child!),
        home: const Scaffold(body: TextField(autofocus: true)),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Cafe is locked'), findsOneWidget);
    expect(device.asked, 1, reason: 'asked without a tap');
    expect(find.byType(TextField).hitTestable(), findsNothing);
    device.answer = true;
    await tester.tap(find.text('Unlock'));
    await tester.pumpAndSettle();
    expect(find.text('Cafe is locked'), findsNothing);
    expect(find.byType(TextField).hitTestable(), findsOneWidget);
    // In the app switcher.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    expect(find.byType(TextField).hitTestable(), findsNothing);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(find.byType(TextField).hitTestable(), findsOneWidget);
    lock.lock();
    await tester.pumpAndSettle();
    expect(device.asked, 3, reason: 'asked again');
  });
}

class _Device extends DeviceLock {
  bool answer = true;
  int asked = 0;

  @override
  Future<bool> available({bool biometricOnly = false}) async => true;

  @override
  Future<bool> ask(String reason, {bool biometricOnly = false}) async {
    asked++;
    return answer;
  }
}

/// What the server does with private shelves, for one reader.
class _Server {
  _Server(this._http) {
    _http.listen(_answer);
  }

  static Future<_Server> start() async =>
      _Server(await HttpServer.bind(InternetAddress.loopbackIPv4, 0));

  final HttpServer _http;
  late final address = 'http://127.0.0.1:${_http.port}';
  String? pin;
  bool unlocked = false;
  Set<Object?> books = {};
  Set<Object?> libraries = {};

  Future<void> stop() => _http.close(force: true);

  Future<void> _answer(HttpRequest request) async {
    final text = await utf8.decodeStream(request);
    final body = text.isEmpty
        ? const <String, dynamic>{}
        : jsonDecode(text) as Json;
    final response = request.response..headers.contentType = ContentType.json;
    var status = 200;
    Object answer = const <String, Object>{};
    if (request.uri.path.startsWith('/api/me/private')) {
      final right = body['pin'] == pin;
      switch ((request.method, request.uri.path.split('/').last)) {
        case ('PUT', _):
          pin = body['new'] as String;
          unlocked = true;
        case ('PATCH', _):
          void change(Set<Object?> set, String name) => body['private'] == true
              ? set.addAll(body[name] as List)
              : set.removeAll(body[name] as List);
          change(books, 'books');
          change(libraries, 'libraries');
        case (_, 'unlock') when right:
          unlocked = true;
        case (_, 'lock'):
          unlocked = false;
        case ('GET', _):
          break;
        default:
          status = 403;
      }
      answer = status == 403
          ? {'error': 'No.'}
          : {
              'on': pin != null,
              'unlocked': pin != null && unlocked,
              if (pin != null) ...{
                'books': [...books],
                'libraries': [...libraries],
              },
            };
    } else {
      status = 503;
    }
    response
      ..statusCode = status
      ..write(jsonEncode(answer));
    await response.close();
  }
}
