import 'dart:io';

import 'package:dio/dio.dart' show CancelToken;
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monterrey/data/api.dart';
import 'package:monterrey/data/device_library.dart';
import 'package:monterrey/data/local_library.dart';
import 'package:monterrey/data/models.dart';
import 'package:monterrey/data/session.dart';
import 'package:monterrey/pages/catalogs_page.dart';
import 'package:monterrey/theme/paper_theme.dart';

/// Catalogs through the server (backlog B13.3).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  Future<_FakeApi> open(
    WidgetTester tester, {
    bool admin = true,
    bool download = true,
  }) async {
    tester.view.physicalSize = const Size(900, 3000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final session = _FakeSession();
    final api = session.api! as _FakeApi
      ..admin = admin
      ..download = download;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildPaperTheme(PaperTheme.day),
        home: CatalogsPage(
          session: session,
          device: DeviceLibrary(session.local),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return api;
  }

  testWidgets('a reader browses shelves, filters and searches', (tester) async {
    final api = await open(tester, admin: false);
    expect(find.byTooltip('Add a catalog'), findsNothing);
    await tester.tap(find.text('Kavita'));
    await tester.pumpAndSettle();
    expect(find.text('New this week'), findsOneWidget);
    expect(find.text('Saga'), findsWidgets);
    expect(find.text('37% read'), findsOneWidget);
    expect(find.text('Read'), findsOneWidget); // without downloading it (B13.4)
    expect(find.text('Download'), findsOneWidget);
    expect(find.text('Add to library'), findsNothing);
    expect(find.text('Not in a format Cafe reads (Kindle).'), findsOneWidget);

    await tester.tap(find.text('French (12)'));
    await tester.pumpAndSettle();
    expect(api.asked.last, '/api/catalogs/k/page?url=french');
    await tester.tap(find.text('Libraries'));
    await tester.pumpAndSettle();
    expect(api.asked.last, '/api/catalogs/k/page?url=libraries');
    await tester.enterText(find.byType(TextField), 'jane & co');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(api.asked.last, '/api/catalogs/k/search?q=jane+%26+co&link=find');
    expect(find.text('Search: jane & co'), findsOneWidget);
  });

  testWidgets('a reader who may not download reads online only', (
    tester,
  ) async {
    await open(tester, admin: false, download: false);
    await tester.tap(find.text('Kavita'));
    await tester.pumpAndSettle();
    expect(find.text('Read'), findsOneWidget);
    expect(find.text('Download'), findsNothing);
    expect(find.text('Read on this device'), findsNothing);
  });

  testWidgets('an admin adds a catalog that wants a sign-in', (tester) async {
    final api = await open(tester)
      ..locked = true;
    await tester.tap(find.byTooltip('Add a catalog'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextField, 'Address'),
      'nas.local/opds',
    );
    await tester.tap(find.text('Add').last);
    await tester.pumpAndSettle();
    expect(find.textContaining('needs a sign-in'), findsOneWidget);
    expect(find.text('Use a token instead'), findsNothing);
    await tester.enterText(find.widgetWithText(TextField, 'Card'), 'ada');
    await tester.enterText(find.widgetWithText(TextField, 'Password'), 'pw');
    api.locked = false;
    await tester.tap(find.text('Add').last);
    await tester.pumpAndSettle();
    expect(api.sent, {
      'url': 'nas.local/opds',
      'name': '',
      'user': 'ada',
      'password': 'pw',
    });
    expect(find.text('New this week'), findsOneWidget); // its first page
  });

  testWidgets('a book that can’t be added says why', (tester) async {
    await open(tester);
    await tester.tap(find.text('Kavita'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add to library'));
    await tester.pump();
    expect(find.text('Adding to the library…'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(find.text('the server is short of disk space'), findsOneWidget);
  });

  testWidgets('a reader is told when an admin must sign in', (tester) async {
    final api = await open(tester, admin: false)
      ..locked = true;
    await tester.tap(find.text('Kavita'));
    await tester.pumpAndSettle();
    expect(find.text('Kavita needs an admin.'), findsOneWidget);
    expect(find.text('Sign in'), findsNothing);
    api.locked = false;
  });
}

class _FakeApi extends MonterreyApi {
  _FakeApi() : super(Uri.parse('http://127.0.0.1:9'));
  bool admin = true;
  bool download = true;
  bool locked = false;
  final asked = <String>[];
  Object? sent;

  @override
  Future<Uint8List> bytes(String path) async => throw const AppError('none');

  @override
  Future<({int status, Json data})> answer(
    String path, {
    String method = 'POST',
    Object? data,
    Map<String, String> headers = const {},
    void Function(int)? sent,
    CancelToken? cancel,
    Duration wait = Duration.zero,
  }) async {
    asked.add(path);
    if (path == '/api/catalogs' && method == 'GET') {
      return (
        status: 200,
        data: <String, dynamic>{
          'canAdd': admin,
          'catalogs': [
            {'id': 'k', 'name': 'Kavita'},
          ],
        },
      );
    }
    if (locked) {
      return admin
          ? (
              status: 403,
              data: <String, dynamic>{
                'error': 'sign in',
                'signIn': <String, dynamic>{
                  'password': true,
                  'token': false,
                  'loginLabel': 'Card',
                },
              },
            )
          : (
              status: 502,
              data: <String, dynamic>{'error': 'Kavita needs an admin'},
            );
    }
    if (path.endsWith('/read')) {
      return (
        status: 202,
        data: <String, dynamic>{'id': 'd', 'state': 'downloading'},
      );
    }
    if (path.startsWith('/api/catalog-downloads/')) {
      return (
        status: 200,
        data: <String, dynamic>{
          'id': 'd',
          'state': 'failed',
          'error': 'the server is short of disk space',
        },
      );
    }
    if (method == 'POST') {
      this.sent = data;
      return (status: 201, data: <String, dynamic>{'id': 'n', 'name': 'NAS'});
    }
    return (status: 200, data: _page(admin, download));
  }
}

Json _page(bool admin, bool download) => {
  'title': 'Kavita',
  'canKeep': admin,
  'canDownload': download,
  'search': 'find',
  'navigation': [
    <String, dynamic>{'title': 'Libraries', 'href': 'libraries', 'count': 3},
  ],
  'entries': <Json>[],
  'facets': [
    <String, dynamic>{
      'title': 'Language',
      'links': [
        <String, dynamic>{'title': 'French', 'href': 'french', 'count': 12},
      ],
    },
  ],
  'groups': [
    <String, dynamic>{
      'title': 'New this week',
      'href': 'new',
      'navigation': <Json>[],
      'entries': [
        <String, dynamic>{
          'id': '1',
          'title': 'Saga',
          'authors': ['Fiona Staples'],
          'progress': 37,
          'formats': [
            <String, dynamic>{'kind': 'cbz', 'href': 'saga', 'label': 'CBZ'},
          ],
          'pages': <String, dynamic>{'href': 'pages', 'count': 20},
        },
        <String, dynamic>{
          'id': '2',
          'title': 'Emma',
          'authors': ['Jane Austen'],
          'formats': <Json>[],
          'otherFormats': ['Kindle'],
        },
      ],
    },
  ],
};

class _FakeSession extends Session {
  _FakeSession()
    : super(LocalLibrary(Directory.systemTemp, NativeDatabase.memory())) {
    api = _FakeApi();
  }
}
