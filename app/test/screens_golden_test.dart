// Pictures of the app's screens in both themes, at a tablet's and a phone's
// size (backlog B2.6), drawn from a server's recorded answers
// (tools/sample-library/record_screens.py; `make app-screens`).
// Update with: flutter test --update-goldens test/screens_golden_test.dart
@Tags(['golden'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monterrey/data/api.dart';
import 'package:monterrey/data/device_library.dart';
import 'package:monterrey/data/local_library.dart';
import 'package:monterrey/data/models.dart';
import 'package:monterrey/data/session.dart';
import 'package:monterrey/data/sync_client.dart';
import 'package:monterrey/pages/all_notes_page.dart';
import 'package:monterrey/pages/book_page.dart';
import 'package:monterrey/pages/browse_page.dart';
import 'package:monterrey/pages/change_password_page.dart';
import 'package:monterrey/pages/comic_bookmarks_page.dart';
import 'package:monterrey/pages/connect_page.dart';
import 'package:monterrey/pages/devices_page.dart';
import 'package:monterrey/pages/join_page.dart';
import 'package:monterrey/pages/library_page.dart';
import 'package:monterrey/pages/lists_page.dart';
import 'package:monterrey/pages/private_page.dart';
import 'package:monterrey/pages/reader_page.dart';
import 'package:monterrey/pages/reading_settings_sheet.dart';
import 'package:monterrey/pages/series_page.dart';
import 'package:monterrey/pages/servers_page.dart';
import 'package:monterrey/pages/settings_page.dart';
import 'package:monterrey/pages/stats_page.dart';
import 'package:monterrey/pages/words_page.dart';
import 'package:monterrey/theme/paper_theme.dart';

import 'test_fonts.dart';

final _recorded =
    jsonDecode(File('test/fixtures/screens.json').readAsStringSync()) as Json;

String _id(String title) => (_recorded['books'] as Json)[title] as String;

Book _book(String title) =>
    Book((_recorded['answers'] as Json)['/api/books/${_id(title)}'] as Json);

final _screens = <String, Widget Function(Session)>{
  'library': (session) => LibraryPage(session: session),
  'shelf': (session) => LibraryPage(session: session),
  'book': (session) =>
      BookPage(session: session, summary: _book('Textbook Features')),
  'book-finished': (session) =>
      BookPage(session: session, summary: _book('Notes and Links')),
  'series': (session) =>
      SeriesPage(session: session, id: _recorded['series'] as String),
  'browse': (session) => BrowsePage(session: session),
  'lists': (session) => ListsPage(session: session),
  'list': (session) =>
      ListPage(session: session, id: _recorded['list'] as String),
  'notes': (session) => AllNotesPage(session: session),
  'comic-bookmarks': (session) => ComicBookmarksPage(session: session),
  'words': (session) => WordsPage(session: session),
  'statistics': (session) => StatsPage(session: session),
  'settings': (session) => SettingsPage(session: session),
  'devices': (session) => DevicesPage(session: session),
  'servers': (session) => ServersPage(session: session),
  'private': (session) => PrivatePage(session: session),
  'password': (session) => ChangePasswordPage(session: session),
  'join': (session) => JoinPage(session: session),
  'connect': (session) => ConnectPage(session: session),
  'reading-settings': (session) => Scaffold(
    body: Builder(
      builder: (context) => ReadingSettingsSheet(
        session: session,
        appNight: Theme.of(context).brightness == Brightness.dark,
      ),
    ),
  ),
};

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  setUpAll(loadAppFonts);

  /// Lets files, pictures and the database answer, which a test's own clock
  /// doesn't.
  Future<void> settle(WidgetTester tester, {int rounds = 12}) async {
    for (var i = 0; i < rounds; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> picture(
    WidgetTester tester,
    String name,
    Widget Function() page,
  ) async {
    // flutter_test draws shadows as solid blocks by default; render real ones.
    debugDisableShadows = false;
    addTearDown(tester.view.reset);
    tester.view.devicePixelRatio = 1;
    var first = true;
    for (final (theme, paper) in [
      ('paper', PaperTheme.day),
      ('night', PaperTheme.night),
    ]) {
      for (final (device, size) in [
        ('tablet', const Size(744, 1133)), // an iPad mini
        ('phone', const Size(390, 844)),
      ]) {
        tester.view.physicalSize = size;
        await tester.pumpWidget(
          MaterialApp(
            key: UniqueKey(),
            debugShowCheckedModeBanner: false,
            theme: buildPaperTheme(paper),
            home: page(),
          ),
        );
        // The first time, every cover is still to be fetched.
        await settle(tester, rounds: first ? 40 : 12);
        first = false;
        expect(tester.takeException(), isNull);
        await expectLater(
          find.byType(MaterialApp),
          matchesGoldenFile('goldens/screens/${name}_${theme}_$device.png'),
        );
      }
    }
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 3));
    debugDisableShadows = true;
  }

  for (final MapEntry(key: name, value: page) in _screens.entries) {
    testWidgets(name, (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      final root = Directory.systemTemp.createTempSync('monterrey-screens-');
      final local = LocalLibrary(root, NativeDatabase.memory());
      final server = _Recorded();
      late final _Reader session;
      await tester.runAsync(() async {
        session = _Reader(local)
          ..server = Uri.parse('http://cafe.local:8080')
          ..active = Uri.parse('http://cafe.local:8080')
          ..username = 'ada'
          ..deviceName = 'iPad mini'
          ..clock = () => DateTime.utc(2026, 12, 22, 12);
        final api = session.api = MonterreyApi(
          session.server!,
          token: 'recorded',
          adapter: server,
        );
        final sync = SyncClient(
          account: session.account,
          api: api,
          journal: session.journal,
          onChanged: (_) async {},
        );
        expect(await sync.run(), isTrue);
        sync.close();
        await session.load();
        if (name == 'shelf') {
          await local.setSetting(session.account, 'libraryTab', '-1');
        }
        session.lastSyncedAt = DateTime(2026, 12, 22, 9).millisecondsSinceEpoch;
      });
      await picture(tester, name, () => page(session));
      expect(server.missing, isEmpty, reason: 'answers to record');
      session.dispose();
      await tester.runAsync(local.close);
      root.deleteSync(recursive: true);
    });
  }

  testWidgets('comic', (tester) async {
    FlutterSecureStorage.setMockInitialValues({});
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (_) async => null,
    );
    final root = Directory.systemTemp.createTempSync('monterrey-screens-');
    final local = LocalLibrary(root, NativeDatabase.memory());
    final device = DeviceLibrary(local);
    final book = await tester.runAsync(() async {
      await device.initialize();
      return device.add(
        '../desktop/core/tests/fixtures/low-limit.cbz',
        'Nine pages.cbz',
      );
    });
    await picture(
      tester,
      'comic',
      () => ReaderPage(session: device, book: book!),
    );
    device.dispose();
    await tester.runAsync(local.close);
    root.deleteSync(recursive: true);
  });
}

/// A reader signed in without a server.
class _Reader extends Session {
  _Reader(super.local);
  Future<void> load() => loadAccount();
}

/// The server's recorded answers.
class _Recorded implements HttpClientAdapter {
  final _answers = _recorded['answers'] as Json;
  final missing = <String>{};

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final uri = options.uri;
    final path = uri.hasQuery ? '${uri.path}?${uri.query}' : uri.path;
    final answer = options.method == 'GET' ? _answers[path] : null;
    if (answer == null) {
      missing.add('${options.method} $path');
      return ResponseBody.fromString('{}', 404);
    }
    if (answer case {'base64': final String picture}) {
      return ResponseBody.fromBytes(base64Decode(picture), 200);
    }
    return ResponseBody.fromString(
      jsonEncode(answer),
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}
