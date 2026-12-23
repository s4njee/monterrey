import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monterrey/data/api.dart';
import 'package:monterrey/data/filters.dart';
import 'package:monterrey/data/personal.dart';
import 'package:monterrey/data/local_library.dart';
import 'package:monterrey/data/models.dart';
import 'package:monterrey/data/session.dart';
import 'package:monterrey/pages/library_page.dart';
import 'package:monterrey/theme/paper_theme.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  // The binding blocks the network; one test talks to its own local server.
  setUp(() => HttpOverrides.global = null);
  const comics = LibrarySummary(
    id: 1,
    name: 'Comics',
    books: 12,
    cover: '/api/libraries/1/cover?size=sm&v=a',
  );
  const novels = LibrarySummary(id: 2, name: 'Novels', books: 40);

  test('the picker shows only when there is a library to choose', () {
    expect(showLibraryPicker([], null), isFalse);
    expect(showLibraryPicker([comics], null), isFalse);
    expect(showLibraryPicker([comics], 1), isFalse);
    expect(showLibraryPicker([comics, novels], null), isTrue);
    // A saved choice the reader can no longer see: offer a way back.
    expect(showLibraryPicker([comics], 3), isTrue);
    expect(showLibraryPicker([], 3), isTrue);
  });

  test('libraries survive being saved for offline use', () {
    final saved = jsonEncode([comics.toJson(), novels.toJson()]);
    final back = (jsonDecode(saved) as List)
        .cast<Json>()
        .map(LibrarySummary.fromJson)
        .toList();
    expect(back.map((l) => (l.id, l.name, l.books, l.kind)), [
      (1, 'Comics', 12, 'books'),
      (2, 'Novels', 40, 'books'),
    ]);
    expect(back.map((l) => l.cover), [comics.cover, null]);
  });

  test('a book knows its library, and an older download reads as 0', () {
    expect(Book({'id': 'a', 'libraryId': 2}).libraryId, 2);
    expect(Book({'id': 'b'}).libraryId, 0);
  });

  test('the shelf asks for one library, and lists them all', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final requests = <Uri>[];
    server.listen((request) async {
      requests.add(request.uri);
      request.response.headers.contentType = ContentType.json;
      request.response.write(
        jsonEncode(
          request.uri.path == '/api/libraries'
              ? [
                  {'id': 1, 'name': 'Comics', 'books': 12, 'kind': 'comics'},
                  {'id': 2, 'name': 'Novels', 'books': 40, 'kind': 'books'},
                ]
              : {'items': <Object>[]},
        ),
      );
      await request.response.close();
    });
    final api = MonterreyApi(
      Uri(scheme: 'http', host: server.address.address, port: server.port),
    );

    final libraries = await api.libraries();
    expect(libraries.map((l) => (l.id, l.name, l.books, l.kind)), [
      (1, 'Comics', 12, 'comics'),
      (2, 'Novels', 40, 'books'),
    ]);

    await api.books();
    expect(requests.last.queryParameters.containsKey('library'), isFalse);
    await api.books(library: 2, cursor: 'NEXT');
    expect(requests.last.queryParameters, containsPair('library', '2'));
    expect(requests.last.queryParameters, containsPair('cursor', 'NEXT'));
  });

  testWidgets('choosing a library from the title narrows the shelf', (
    tester,
  ) async {
    final session = _FakeSession();
    final api = session.api! as _FakeApi;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildPaperTheme(PaperTheme.day),
        home: LibraryPage(session: session),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Library'), findsOneWidget);
    expect(find.byTooltip('Choose a library'), findsOneWidget);
    expect(api.shelves, [null]);
    expect(find.byKey(const ValueKey('c')), findsOneWidget);
    expect(find.byKey(const ValueKey('n')), findsOneWidget);

    await tester.tap(find.byTooltip('Choose a library'));
    await tester.pumpAndSettle();
    expect(find.text('All libraries'), findsOneWidget);
    expect(find.text('2'), findsOneWidget); // books in all libraries
    await tester.tap(find.text('Comics'));
    await tester.pumpAndSettle();

    // A Comics library opens on its series (B10.1).
    expect(api.seriesOf, [1]);
    expect(find.text('Comics'), findsOneWidget); // the title
    expect(find.byKey(const ValueKey('series:s')), findsOneWidget);
    expect(find.byKey(const ValueKey('c')), findsNothing);
    expect(find.byKey(const ValueKey('n')), findsNothing);
    expect(
      await session.local.setting(session.account, 'library'),
      '1',
      reason: 'the choice is kept for next time',
    );

    await tester.tap(find.byTooltip('Choose a library'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('All libraries'));
    await tester.pumpAndSettle();
    expect(api.shelves.last, isNull);
    expect(find.text('Library'), findsOneWidget);
    expect(find.byKey(const ValueKey('n')), findsOneWidget);
  });
}

class _FakeApi extends MonterreyApi {
  _FakeApi() : super(Uri.parse('http://127.0.0.1:9'));
  final shelves = <int?>[];
  final seriesOf = <int?>[];

  @override
  Future<Json> series({
    String? status,
    String sort = 'recent',
    String? query,
    String? cursor,
    int? library,
    String decade = '',
    int? year,
    BookFilters filters = const BookFilters(),
  }) async {
    seriesOf.add(library);
    return {
      'items': [
        {'id': 's', 'name': 'Saga', 'library': 'Comics', 'kind': 'comics'},
      ],
    };
  }

  @override
  Future<Json> home() async => {};

  // As an older server answers: every book is shown instead.
  @override
  Future<List<HomeShelf>> homeShelves() async =>
      throw const AppError('', status: 404);

  @override
  Future<List<LibrarySummary>> libraries() async => const [
    LibrarySummary(
      id: 1,
      name: 'Comics',
      books: 1,
      kind: 'comics',
      cover: '/api/libraries/1/cover?size=sm&v=a',
    ),
    LibrarySummary(id: 2, name: 'Novels', books: 1),
  ];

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
    shelves.add(library);
    return {
      'items': [
        if (library != 2)
          {'id': 'c', 'title': 'Saga', 'format': 'cbz', 'libraryId': 1},
        if (library != 1)
          {'id': 'n', 'title': 'Emma', 'format': 'epub', 'libraryId': 2},
      ],
    };
  }
}

class _FakeSession extends Session {
  _FakeSession()
    : super(LocalLibrary(Directory.systemTemp, NativeDatabase.memory())) {
    api = _FakeApi();
  }

  @override
  Future<bool> syncNow({bool flushProgress = false}) async => true;

  @override
  Future<File?> cover(Book book, {bool large = false}) async => null;
}
