import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monterrey/data/local_library.dart';
import 'package:monterrey/data/server_discovery.dart';
import 'package:monterrey/data/session.dart';
import 'package:monterrey/pages/connect_page.dart';
import 'package:monterrey/theme/paper_theme.dart';

void main() {
  // Each test session gets its own in-memory database.
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  group('discoveredAddress', () {
    test('prefers IPv4 over IPv6 and skips link-local', () {
      final uri = discoveredAddress(
        addresses: ['fe80::1%en0', 'fd00::4', '192.168.1.20'],
        hostname: 'monterrey-attic.local.',
        port: 8080,
      );
      expect(uri.toString(), 'http://192.168.1.20:8080');
    });

    test('uses routable IPv6, then the .local host name', () {
      expect(
        discoveredAddress(
          addresses: ['fe80::1', 'fd00::4'],
          port: 8080,
        ).toString(),
        'http://[fd00::4]:8080',
      );
      expect(
        discoveredAddress(
          addresses: ['fe80::1'],
          hostname: 'monterrey-attic.local.',
          port: 8080,
        ).toString(),
        'http://monterrey-attic.local:8080',
      );
    });

    test('an advertised public URL wins', () {
      final uri = discoveredAddress(
        addresses: ['192.168.1.20'],
        port: 8080,
        attributes: {'url': 'https://books.example.ts.net'},
      );
      expect(uri.toString(), 'https://books.example.ts.net');
    });

    test('refuses plain http to a public address', () {
      expect(discoveredAddress(addresses: ['8.8.8.8'], port: 80), isNull);
      expect(discoveredAddress(addresses: ['192.168.1.2'], port: 0), isNull);
    });

    test('label shows host and port, bracketing IPv6', () {
      expect(
        DiscoveredServer(
          name: 'a',
          address: Uri.parse('http://192.168.1.20:8080'),
        ).label,
        '192.168.1.20:8080',
      );
      expect(
        DiscoveredServer(
          name: 'a',
          address: Uri.parse('http://[fd00::4]:8080'),
        ).label,
        '[fd00::4]:8080',
      );
    });
  });

  group('connect screen', () {
    testWidgets('lists servers on the network and connects to the one tapped', (
      tester,
    ) async {
      final discovery = _FakeDiscovery();
      final session = _RecordingSession();
      await tester.pumpWidget(
        _app(ConnectPage(session: session, discovery: discovery)),
      );
      expect(find.text('Looking for servers…'), findsOneWidget);

      discovery.emit([
        DiscoveredServer(
          name: 'Monterrey on attic',
          address: Uri.parse('http://192.168.1.20:8080'),
        ),
        DiscoveredServer(
          name: 'Attic',
          address: Uri.parse('http://monterrey-attic.local:8080'),
        ),
      ]);
      await tester.pump();
      expect(find.text('Monterrey on attic'), findsOneWidget);
      expect(find.text('monterrey-attic.local:8080'), findsOneWidget);
      expect(find.text('Looking for servers…'), findsNothing);

      await tester.tap(find.text('Monterrey on attic'));
      await tester.pump();
      expect(session.connected, 'http://192.168.1.20:8080');
      expect(
        find.widgetWithText(TextField, '192.168.1.20:8080'),
        findsOneWidget,
      );

      await tester.pumpWidget(const SizedBox());
      expect(
        discovery.cancelled,
        isTrue,
        reason: 'leaving the screen stops browsing',
      );
    });

    testWidgets(
      'says so when nothing is found, and hides the list if browsing fails',
      (tester) async {
        final discovery = _FakeDiscovery();
        await tester.pumpWidget(
          _app(ConnectPage(session: _RecordingSession(), discovery: discovery)),
        );
        discovery.emit(const []);
        await tester.pump(const Duration(seconds: 7));
        expect(find.textContaining('No servers found'), findsOneWidget);

        discovery.fail();
        await tester.pump();
        expect(find.text('On this network'.toUpperCase()), findsNothing);
        expect(find.text('On this network'), findsNothing);
        expect(find.textContaining('No servers found'), findsNothing);
        expect(find.text('Server address'), findsOneWidget);
      },
    );

    testWidgets('an away address goes with the server address', (tester) async {
      final session = _RecordingSession();
      await tester.pumpWidget(
        _app(ConnectPage(session: session, discovery: _FakeDiscovery())),
      );
      await tester.enterText(
        find.widgetWithText(TextField, 'Server address'),
        '192.168.1.20:8080',
      );
      await tester.enterText(
        find.widgetWithText(TextField, 'Away address (optional)'),
        'books.tail1234.ts.net',
      );
      await tester.tap(find.text('Connect'));
      await tester.pump();
      expect(session.connected, '192.168.1.20:8080');
      expect(session.connectedAway, 'books.tail1234.ts.net');
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('signing in again does not browse', (tester) async {
      final discovery = _FakeDiscovery();
      final session = _RecordingSession()
        ..server = Uri.parse('http://192.168.1.20:8080');
      await tester.pumpWidget(
        _app(ConnectPage(session: session, signIn: true, discovery: discovery)),
      );
      expect(discovery.listened, isFalse);
    });
  });
}

Widget _app(Widget home) =>
    MaterialApp(theme: buildPaperTheme(PaperTheme.day), home: home);

class _FakeDiscovery implements ServerDiscovery {
  final _out = StreamController<List<DiscoveredServer>>();
  bool listened = false;
  bool cancelled = false;

  void emit(List<DiscoveredServer> servers) => _out.add(servers);
  void fail() => _out.addError(StateError('no multicast'));

  @override
  Stream<List<DiscoveredServer>> servers() {
    _out.onListen = () => listened = true;
    _out.onCancel = () => cancelled = true;
    return _out.stream;
  }
}

class _RecordingSession extends Session {
  _RecordingSession()
    : super(LocalLibrary(Directory.systemTemp, NativeDatabase.memory()));
  String? connected;

  String? connectedAway;

  @override
  Future<String> provider() async => '';

  @override
  Future<void> connect(String input, {String? awayInput}) async {
    connected = input;
    connectedAway = awayInput;
  }
}
