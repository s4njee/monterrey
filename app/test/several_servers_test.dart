import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monterrey/data/local_library.dart';
import 'package:monterrey/data/saved_server.dart';
import 'package:monterrey/data/session.dart';
import 'package:monterrey/pages/servers_page.dart';
import 'package:monterrey/theme/paper_theme.dart';

import 'downloads_test.dart' show FakeTransport;

/// B12.5: two servers signed in to at once, each with its own unsent changes.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  // The binding blocks the network; these tests talk to their own local servers.
  setUp(() => HttpOverrides.global = null);

  late LocalLibrary local;
  late _Server home;
  late _Server friend;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    local = LocalLibrary(Directory.systemTemp, NativeDatabase.memory());
    home = await _Server.start('home');
    friend = await _Server.start('friend');
  });
  tearDown(() async {
    await home.close();
    await friend.close();
    await local.close();
  });

  Session open() => Session(local, downloadTransport: FakeTransport());

  Future<void> signIn(Session session, _Server server) async {
    await session.connect(server.address);
    await session.signIn('reader', 'secret');
  }

  Future<void> until(bool Function() done) async {
    for (var i = 0; i < 100 && !done(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    expect(done(), isTrue);
  }

  Future<void> read(Session session, String book) =>
      session.savePosition(session.account, book, {'href': 'ch1.xhtml'}, 0.2);

  test('each server keeps its place, and is sent its own changes', () async {
    final session = open();
    await signIn(session, home);
    final homeAccount = session.account;
    home.down = true;
    await read(session, 'mine');

    await session.addServer();
    expect(session.authenticated, isFalse);
    expect(session.server, isNull);
    await signIn(session, friend);
    expect(session.account, isNot(homeAccount));
    expect(session.others.single.account, homeAccount);
    expect(await session.pendingFor(session.others.single), 1);
    await read(session, 'theirs');
    await until(() => friend.got.contains('PUT /api/books/theirs/progress'));
    expect(friend.got.where((r) => r.contains('mine')), isEmpty);

    // Back within reach: sent without switching to it.
    home.down = false;
    await session.syncNow(flushProgress: true);
    await until(() => home.got.contains('PUT /api/books/mine/progress'));
    expect(home.got.where((r) => r.contains('theirs')), isEmpty);
    session.dispose();

    // A restart remembers both.
    final again = open();
    addTearDown(again.dispose);
    await again.initialize();
    expect(again.server.toString(), friend.address);
    expect(again.others.single.server.toString(), home.address);
    await again.switchTo(again.others.single);
    expect(again.account, homeAccount);
    expect(again.authenticated, isTrue);
    expect(again.others.single.server.toString(), friend.address);
  });

  test('adding a server can be called off, also after a restart', () async {
    final session = open();
    await signIn(session, home);
    await session.addServer();
    session.dispose();
    final again = open();
    addTearDown(again.dispose);
    await again.initialize();
    expect(again.server, isNull);
    await again.switchTo(again.others.single);
    expect(again.authenticated, isTrue);
    expect(again.others, isEmpty);
  });

  test('signing in again leaves one entry, signing out leaves none', () async {
    final session = open();
    addTearDown(session.dispose);
    await signIn(session, home);
    await session.addServer();
    await signIn(session, home);
    expect(session.others, isEmpty);
    await session.signOut(removeDownloads: false);
    await session.addServer();
    expect(session.others, isEmpty);
  });

  testWidgets('the page lists them and switches', (tester) async {
    final session = _TwoServers(local);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildPaperTheme(PaperTheme.day),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => ServersPage(session: session),
              ),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('home.local:8080'), findsOneWidget);
    expect(find.text('reader · in use'), findsOneWidget);
    expect(find.text('guest · 3 waiting to sync'), findsOneWidget);
    await tester.tap(find.text('books.example.com'));
    await tester.pumpAndSettle();
    expect(session.used, session.others.single);
    expect(find.byType(ServersPage), findsNothing);
  });
}

class _TwoServers extends Session {
  _TwoServers(super.local);
  SavedServer? used;

  @override
  SavedServer get current => SavedServer(
    server: Uri.parse('http://home.local:8080'),
    username: 'reader',
  );

  @override
  final others = [
    SavedServer(
      server: Uri.parse('https://books.example.com'),
      username: 'guest',
      token: 'token',
    ),
  ];

  @override
  Future<int> pendingFor(SavedServer other) async => 3;

  @override
  Future<void> switchTo(SavedServer other) async => used = other;
}

class _Server {
  _Server._(this._server, this._token) {
    _server.listen(_answer);
  }

  static Future<_Server> start(String token) async =>
      _Server._(await HttpServer.bind(InternetAddress.loopbackIPv4, 0), token);

  final HttpServer _server;
  final String _token;
  final got = <String>[];
  bool down = false;

  String get address => 'http://127.0.0.1:${_server.port}';
  Future<void> close() => _server.close(force: true);

  Future<void> _answer(HttpRequest request) async {
    await request.drain<void>();
    final path = request.uri.path;
    final response = request.response;
    if (down) {
      response.statusCode = 503;
    } else if (path == '/healthz') {
      response.write('ok');
    } else {
      response.headers.contentType = ContentType.json;
      if (path == '/api/info') {
        response.write(
          jsonEncode({
            'service': 'monterrey',
            'version': 'test',
            'apiVersion': 1,
          }),
        );
      } else if (path == '/api/auth/login') {
        response.write(
          jsonEncode({
            'user': {'id': 1, 'username': 'reader'},
            'token': _token,
            'device': {'id': 8, 'name': 'Test device'},
          }),
        );
      } else {
        expect(
          request.headers.value(HttpHeaders.authorizationHeader),
          'Bearer $_token',
        );
        got.add('${request.method} $path');
        response.write(
          jsonEncode(
            path == '/api/sync'
                ? {'changes': [], 'nextCursor': 0, 'hasMore': false}
                : <String, Object>{},
          ),
        );
      }
    }
    await response.close();
  }
}
