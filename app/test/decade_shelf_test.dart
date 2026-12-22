import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monterrey/data/api.dart';
import 'package:monterrey/data/filters.dart';
import 'package:monterrey/data/personal.dart';
import 'package:monterrey/data/decades.dart';
import 'package:monterrey/data/local_library.dart';
import 'package:monterrey/data/models.dart';
import 'package:monterrey/data/session.dart';
import 'package:monterrey/pages/library_page.dart';
import 'package:monterrey/theme/paper_theme.dart';

/// Browsing comics by decade on the shelf (backlog B9.2, B9.3).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  Future<void> open(WidgetTester tester, Session session) async {
    await tester.pumpWidget(
      MaterialApp(
        key: UniqueKey(),
        theme: buildPaperTheme(PaperTheme.day),
        home: LibraryPage(session: session),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('a decade shows its comics in order, or by series, and is kept', (
    tester,
  ) async {
    final session = _FakeSession();
    final api = session.api! as _FakeApi;
    await open(tester, session);
    expect(find.text('On your shelf'), findsOneWidget);
    expect(api.asked.last, (sort: 'recent', decade: '', year: null, query: ''));

    await tester.tap(find.textContaining('1990s'));
    await tester.pumpAndSettle();
    expect(api.asked.last, (
      sort: 'published',
      decade: '1990',
      year: null,
      query: '',
    ));
    expect(find.text('1990s comics'), findsOneWidget);
    expect(find.text('Recent ▾'), findsNothing);

    await tester.tap(find.text('By series'));
    await tester.pumpAndSettle();
    expect(api.asked.last.sort, 'grouped');
    expect(find.text('Series 0'), findsOneWidget);

    await tester.tap(find.text('1991'));
    await tester.pumpAndSettle();
    expect(api.asked.last.year, 1991);
    expect(find.text('1991 comics'), findsOneWidget);

    // Next time: the decade and the order, not the year.
    await open(tester, session);
    expect(api.asked.last, (
      sort: 'grouped',
      decade: '1990',
      year: null,
      query: '',
    ));
    // Another library has its own.
    await tester.tap(find.byTooltip('Choose a library'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Comics').last);
    await tester.pumpAndSettle();
    expect(api.asked.last.decade, '');
  });

  testWidgets('a search has its own decade, and forgets it', (tester) async {
    final session = _FakeSession();
    final api = session.api! as _FakeApi;
    await open(tester, session);
    await tester.tap(find.textContaining('1990s'));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Search library'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'issue');
    await tester.pumpAndSettle(const Duration(milliseconds: 500));
    expect(api.asked.last.decade, '');
    expect(api.asked.last.query, 'issue');
    await tester.tap(find.textContaining('1990s'));
    await tester.pumpAndSettle();
    expect(api.asked.last.decade, '1990');
    expect(api.asked.last.query, 'issue');
    expect(find.text('By series'), findsNothing);
    expect(find.text('1994'), findsOneWidget);
  });

  testWidgets('a refresh a long way down keeps the pages already loaded', (
    tester,
  ) async {
    final session = _FakeSession();
    final api = session.api! as _FakeApi;
    await open(tester, session);
    await tester.tap(find.textContaining('1990s'));
    await tester.pumpAndSettle();
    final list = find.byType(Scrollable).last;
    ScrollPosition shelf() => tester
        .stateList<ScrollableState>(find.byType(Scrollable))
        .firstWhere((s) => s.axisDirection == AxisDirection.down)
        .position;
    expect(list, findsOneWidget);
    for (var i = 0; i < 4; i++) {
      shelf().jumpTo(shelf().maxScrollExtent);
      await tester.pumpAndSettle();
    }
    final (at, end) = (shelf().pixels, shelf().maxScrollExtent);
    expect(end, greaterThan(3000));

    session.syncUpdates.value++;
    await tester.pumpAndSettle();
    expect(shelf().pixels, at);
    expect(shelf().maxScrollExtent, greaterThanOrEqualTo(end));
    // And it still goes on from there, without repeating any.
    while (api.more) {
      shelf().jumpTo(shelf().maxScrollExtent);
      await tester.pumpAndSettle();
    }
    shelf().jumpTo(shelf().maxScrollExtent);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('b299')), findsOneWidget);
  });

  testWidgets('a decade whose comics have gone is dropped', (tester) async {
    final session = _FakeSession();
    final api = session.api! as _FakeApi..counts = Decades.none;
    await session.local.setSetting(session.account, 'decade.all', '1960');
    await open(tester, session);
    expect(api.asked.last.decade, '');
    expect(find.text('All years'), findsNothing);
    expect(find.text('On your shelf'), findsOneWidget);
  });
}

typedef _Asked = ({String sort, String decade, int? year, String query});

class _FakeApi extends MonterreyApi {
  _FakeApi() : super(Uri.parse('http://127.0.0.1:9'));
  final asked = <_Asked>[];
  Decades counts = const Decades([(1960, 3), (1990, 300)], 2);
  bool more = true;

  @override
  Future<Json> home() async => {};

  // As an older server answers: every book is shown instead.
  @override
  Future<List<HomeShelf>> homeShelves() async =>
      throw const AppError('', status: 404);

  @override
  Future<List<LibrarySummary>> libraries() async => const [
    LibrarySummary(id: 1, name: 'Comics', books: 1, kind: 'comics'),
    LibrarySummary(id: 2, name: 'Novels', books: 1),
  ];

  @override
  Future<Decades> decades({
    String? status,
    String? query,
    int? library,
    BookFilters filters = const BookFilters(),
  }) async => counts;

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
    asked.add((sort: sort, decade: decade, year: year, query: query ?? ''));
    return {'items': <Json>[]};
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
    if (cursor == null) {
      asked.add((sort: sort, decade: decade, year: year, query: query ?? ''));
    }
    final from = int.parse(cursor ?? '0');
    if (cursor != null) more = from + 60 < 300;
    return {
      'items': [
        for (var i = from; i < from + 60; i++)
          {
            'id': 'b$i',
            'title': 'Issue $i',
            'format': 'cbz',
            'year': 1990,
            'series': 'Series ${i ~/ 20}',
            'libraryId': 1,
          },
      ],
      if (from + 60 < 300) 'nextCursor': '${from + 60}',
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
