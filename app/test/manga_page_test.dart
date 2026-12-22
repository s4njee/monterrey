import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monterrey/data/api.dart';
import 'package:monterrey/data/local_library.dart';
import 'package:monterrey/data/manga.dart';
import 'package:monterrey/data/models.dart';
import 'package:monterrey/data/session.dart';
import 'package:monterrey/pages/manga_page.dart';
import 'package:monterrey/theme/paper_theme.dart';

/// The Manga page (backlog B9.6).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  Future<_FakeApi> open(WidgetTester tester, {bool admin = true}) async {
    tester.view.physicalSize = const Size(1200, 6000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final session = _FakeSession();
    final api = session.api! as _FakeApi..admin = admin;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildPaperTheme(PaperTheme.day),
        home: MangaPage(session: session),
      ),
    );
    await tester.pumpAndSettle();
    return api;
  }

  testWidgets('comics show their licence, download, and open', (tester) async {
    final opened = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('dev.monterrey/lookup'),
      (call) async {
        opened.add((call.arguments as Map)['url'] as String);
        return null;
      },
    );
    final api = await open(tester);
    expect(find.text('Little Nemo'), findsWidgets);
    expect(find.text('1905 · Public domain · 295 MB'), findsOneWidget);
    await tester.tap(find.text('Licence: CC BY 4.0'));
    await tester.tap(find.text('Read free on MANGA Plus').first);
    await tester.pump();
    expect(opened, [
      'https://creativecommons.org/licenses/by/4.0/',
      'https://mangaplus.example/',
    ]);

    final row = find.byKey(const ValueKey('nemo'));
    final download = find.descendant(of: row, matching: find.text('Download'));
    await tester.tap(download);
    await tester.pump();
    await tester.pump();
    expect(find.text('Downloading…'), findsOneWidget);
    api.state = {'bookId': 'b1'};
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: row, matching: find.text('Open')),
      findsOneWidget,
    );
    expect(api.downloads, ['nemo']);
  });

  testWidgets('a series shows its newest issues, and is followed', (
    tester,
  ) async {
    final api = await open(tester);
    expect(find.text('9. Episode 9'), findsWidgets);
    expect(find.text('3. Episode 3'), findsNothing);
    await tester.tap(find.text('Show all 9 issues'));
    await tester.pumpAndSettle();
    expect(find.text('1. Episode 1'), findsWidgets);
    expect(find.text('New issue'), findsNothing);
    await tester.tap(find.bySemanticsLabel('Follow Pepper&Carrot'));
    await tester.pumpAndSettle();
    expect(api.followed, isTrue);
    expect(find.text('New issue'), findsOneWidget);
    await tester.tap(find.text('Mark new issues as seen'));
    await tester.pumpAndSettle();
    expect(find.text('New issue'), findsNothing);

    await tester.enterText(find.byType(TextField), 'one piece');
    await tester.pumpAndSettle();
    expect(find.text('Pepper&Carrot'), findsNothing);
    expect(find.text('One Piece'), findsWidgets);
  });

  testWidgets('someone who can’t download is told who can', (tester) async {
    await open(tester, admin: false);
    expect(find.text('Download'), findsNothing);
    expect(find.textContaining('Someone who manages'), findsOneWidget);
  });
}

class _FakeApi extends MonterreyApi {
  _FakeApi() : super(Uri.parse('http://127.0.0.1:9'));
  bool admin = true;
  bool followed = false;
  bool seen = false;
  Json state = {};
  final downloads = <String>[];

  @override
  Future<Uint8List> bytes(String path) async => throw const AppError('none');

  @override
  Future<MangaListing> manga() async => MangaListing.fromJson({
    'country': '',
    'countries': ['GB', 'US'],
    'follows': [21],
    'services': [
      {'name': 'MANGA Plus', 'about': 'Free chapters.', 'available': true},
      {'name': 'VIZ', 'about': '', 'available': false},
    ],
    'series': [
      {
        'id': 21,
        'title': 'One Piece',
        'publisher': 'Shueisha',
        'services': ['MANGA Plus'],
        'links': {'MANGA Plus': 'https://mangaplus.example/'},
        'followed': true,
      },
    ],
  });

  @override
  Future<FreeListing> freeComics() async => FreeListing.fromJson({
    'canDownload': admin,
    'shelves': [
      {
        'id': 'pepper',
        'title': 'Pepper&Carrot',
        'page': 'https://pepper.example/',
        'source': 'peppercarrot.com',
        'licence': {
          'name': 'CC BY 4.0',
          'url': 'https://creativecommons.org/licenses/by/4.0/',
        },
        'followable': true,
        'followed': followed,
        'items': [
          for (var n = 9; n > 0; n--)
            {
              'id': 'pepper-$n',
              'title': 'Episode $n',
              'author': 'David Revoy',
              'number': n,
              'new': followed && !seen && n == 9,
            },
        ],
      },
      {
        'id': 'early',
        'title': 'Early comics',
        'page': 'https://archive.org/',
        'source': 'Internet Archive',
        'licence': {'name': 'Public domain', 'url': 'https://pd.example/'},
        'items': [
          {
            'id': 'nemo',
            'title': 'Little Nemo',
            'author': 'Winsor McCay',
            'year': 1905,
            'size': 295457942,
            ...state,
          },
        ],
      },
    ],
  });

  @override
  Future<FreeListing> followComics(String id, bool follow) {
    seen = followed && follow;
    followed = follow;
    return freeComics();
  }

  @override
  Future<void> downloadComic(String id) async {
    downloads.add(id);
    state = {'state': 'downloading'};
  }
}

class _FakeSession extends Session {
  _FakeSession()
    : super(LocalLibrary(Directory.systemTemp, NativeDatabase.memory())) {
    api = _FakeApi();
  }
}
