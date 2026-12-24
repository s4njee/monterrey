import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monterrey/data/api.dart';
import 'package:monterrey/data/decades.dart';
import 'package:monterrey/data/filters.dart';
import 'package:monterrey/data/local_library.dart';
import 'package:monterrey/data/models.dart';
import 'package:monterrey/data/personal.dart';
import 'package:monterrey/data/reading_session.dart';
import 'package:monterrey/data/series.dart';
import 'package:monterrey/data/session.dart';
import 'package:monterrey/data/sync_journal.dart';
import 'package:monterrey/pages/library_page.dart';
import 'package:monterrey/pages/lists_page.dart';
import 'package:monterrey/pages/series_page.dart';
import 'package:monterrey/pages/stats_page.dart';
import 'package:monterrey/theme/paper_theme.dart';

Json _shared(String name) =>
    jsonDecode(File('../design/$name.json').readAsStringSync()) as Json;

Book _issue(int n, {String status = '', double progress = 0}) => Book({
  'id': 'i$n',
  'title': 'Saga #$n',
  'format': 'cbz',
  'authors': ['Ann Writer'],
  'series': 'Saga',
  'seriesId': 's',
  'seriesIndex': n,
  'libraryId': 1,
  'state': {'status': status, 'totalProgression': progress},
});

void main() {
  group('shared with the web', () {
    final page = _shared('series-page');
    test('a series\' sections, labels and gaps', () {
      for (final json in (page['labels'] as List).cast<Json>()) {
        final book = Book({
          'id': 'x',
          'format': 'cbz',
          ...json['book'] as Json,
        });
        final kind = json['kind'] as String;
        expect(seriesLabel(book, kind), json['label'], reason: '$json');
        expect(seriesSection(book, kind), json['section'], reason: '$json');
      }
      for (final json in (page['have'] as List).cast<Json>()) {
        final numbers = (json['numbers'] as List).cast<num>();
        expect(haveText(numbers.map((n) => n.toDouble())), json['text']);
      }
    });

    for (final json
        in (_shared('reading-session')['cases'] as List).cast<Json>()) {
      test('time read: ${json['name']}', () {
        var id = 0;
        final clock = SessionClock(() => '${id++}');
        for (final turn in (json['turns'] as List).cast<List>()) {
          clock.turn(
            turn[0] as String,
            (turn[1] as num).toDouble(),
            turn[2] as int,
          );
        }
        final end = json['end'] as List;
        clock.pause(end[0] as String, (end[1] as num).toDouble());
        expect([
          for (final s in clock.sittings)
            if (s.seconds >= leastSessionSeconds)
              {'day': s.day, 'seconds': s.seconds.round(), 'pages': s.pages},
        ], json['sessions']);
      });
    }
  });

  test('filters go to a listing\'s query and back', () {
    const query =
        'author=Ann+Writer&author=B&genre=Space&kind=comics&series=none'
        '&yearFrom=1960&rating=4';
    final filters = BookFilters.fromQuery(Uri(query: query).queryParametersAll);
    expect(filters.terms, hasLength(3));
    expect(BookFilters.fromQuery(filters.query).query, filters.query);
    expect(filters.chips.map((c) => c.$1), [
      'Ann Writer',
      'B',
      'Space',
      'Comics',
      'Not in a series',
      'Since 1960',
      'Rated 4 or more',
    ]);
    // Nothing that a server would refuse is kept.
    expect(
      BookFilters.fromQuery(
        Uri(query: 'kind=x&rating=nine&series=abc').queryParametersAll,
      ).isEmpty,
      isTrue,
    );
    final choice = ShelfChoice.fromQuery('status=unread&library=2&$query');
    expect((choice.status, choice.library), ('unread', 2));
    expect(ShelfChoice.fromQuery(choice.query).query, choice.query);
  });

  test('offline, filters go by what the app knows of a book', () {
    final book = _issue(1);
    bool has(BookFilters f, {int rating = 0}) =>
        f.matches(book, kind: 'comics', rating: rating);
    expect(has(BookFilters.of('person', 'ann writer')), isTrue);
    expect(has(BookFilters.of('person', 'Someone')), isFalse);
    expect(has(const BookFilters().withValue('format', 'comics')), isTrue);
    expect(has(const BookFilters().withValue('series', 'none')), isFalse);
    expect(has(const BookFilters().withValue('yearTo', '1990')), isFalse);
    final rated = const BookFilters().withValue('rating', '4');
    expect((has(rated), has(rated, rating: 5)), (false, true));
  });

  test('without the server, the next book is the next one downloaded', () {
    final books = [_issue(3), _issue(1), _issue(2)];
    expect(nextOf(books[1], books, 'comics')?.id, 'i2');
    expect(nextOf(books[0], books, 'comics'), isNull);
  });

  test('a review, readings and time wait here for the next sync', () async {
    final session = _FakeSession();
    addTearDown(session.local.close);
    final book = _issue(1);
    await session.saveReview(book, (rating: 4, text: 'Good'));
    await session.saveReading(book, Reading('r1', startedAt: 1, finishedAt: 2));
    final sitting = Sitting('s1', '2026-12-22')
      ..seconds = 61
      ..pages = 3;
    await session.saveSitting(session.account, book.id, sitting);
    // Under ten seconds is a glance.
    await session.saveSitting(
      session.account,
      book.id,
      Sitting('s2', '2026-12-22')..seconds = 5,
    );
    expect(session.review(book.id), (rating: 4, text: 'Good'));
    expect(session.readings(book.id).single.finishedAt, 2);

    final waiting = await session.journal.pending(session.account);
    Json sent(SyncKind kind) =>
        waiting.singleWhere((record) => record.kind == kind).value;
    expect(sent(SyncKind.review), containsPair('rating', 4));
    expect(sent(SyncKind.session), containsPair('seconds', 61));

    await session.deleteReading(book, session.readings(book.id).single);
    expect(session.readings(book.id), isEmpty);
  });

  group('screens', () {
    late _FakeSession session;
    late _FakeApi api;

    Future<void> open(
      WidgetTester tester,
      Widget page, {
      Size size = const Size(1000, 1400),
      double text = 1,
    }) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = text;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearAllTestValues);
      await tester.pumpWidget(
        MaterialApp(theme: buildPaperTheme(PaperTheme.day), home: page),
      );
      await tester.pumpAndSettle();
    }

    setUp(() {
      session = _FakeSession();
      api = session.api! as _FakeApi;
    });

    for (final (size, text) in [
      (const Size(1000, 1400), 1.0),
      (const Size(360, 720), 1.0),
      (const Size(360, 720), 2.0),
    ]) {
      testWidgets('the home page fits $size at ${text}x', (tester) async {
        await open(
          tester,
          LibraryPage(session: session),
          size: size,
          text: text,
        );
        expect(find.text('On deck'), findsOneWidget);
        expect(find.byKey(const ValueKey('ondeck:i2')), findsOneWidget);
        expect(find.text('Hidden shelf'), findsNothing);
        await tester.tap(find.text('All'));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('i1')), findsOneWidget);
      });
    }

    testWidgets('a shelf\'s See all opens its listing', (tester) async {
      await open(tester, LibraryPage(session: session));
      await tester.tap(find.text('See all'));
      await tester.pumpAndSettle();
      expect(find.text('Back'), findsOneWidget);
      expect(find.text('Short ones'), findsOneWidget);
      expect(api.asked.last, contains('pagesMax=100'));
    });

    testWidgets('shelves are put in order and hidden', (tester) async {
      await open(tester, LibraryPage(session: session));
      await tester.tap(find.text('Arrange this page…'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('On deck'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(api.put, {
        'shelves/home': {
          'order': ['ondeck', 'updated', 'filter:f', 'gone'],
          'hidden': ['gone', 'ondeck'],
        },
      });
    });

    testWidgets('books are chosen, and marked together', (tester) async {
      await open(tester, LibraryPage(session: session));
      await tester.tap(find.text('All'));
      await tester.pumpAndSettle();
      await tester.longPress(find.byKey(const ValueKey('i1')));
      await tester.pumpAndSettle();
      expect(find.text('1 book chosen'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('i2')));
      await tester.pumpAndSettle();
      expect(find.text('2 books chosen'), findsOneWidget);
      await tester.tap(find.byTooltip('Mark as'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Stopped reading'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Mark as'), findsNothing);
      final waiting = await session.journal.pending(session.account);
      expect(
        [
          for (final r in waiting)
            if (r.kind == SyncKind.status) r.value['status'],
        ],
        ['stopped', 'stopped'],
      );
    });

    testWidgets('a filter narrows the shelf and is saved', (tester) async {
      await open(tester, LibraryPage(session: session));
      await tester.tap(find.text('All'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Filters'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Any format'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('CBZ').last);
      await tester.pumpAndSettle();
      expect(api.asked.last, contains('format=cbz'));
      final name = find.widgetWithText(TextField, 'Save this filter as');
      await tester.scrollUntilVisible(
        name,
        200,
        scrollable: find
            .descendant(
              of: find.byType(DraggableScrollableSheet),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.enterText(name, 'Scans');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(api.put.values.single, {
        'name': 'Scans',
        'query': 'format=cbz',
        'series': false,
        'pinned': false,
      });
    });

    for (final (size, text) in [
      (const Size(1000, 1400), 1.0),
      (const Size(360, 720), 1.6),
    ]) {
      testWidgets('a series page fits $size at ${text}x', (tester) async {
        await open(
          tester,
          SeriesPage(session: session, id: 's'),
          size: size,
          text: text,
        );
        expect(find.text('Continue · #2'), findsOneWidget);
        expect(find.text('Mark all as read'), findsOneWidget);
        await tester.scrollUntilVisible(
          find.text('#4'),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        expect(find.text('You have 1–2 and 4'), findsOneWidget);
      });
    }

    testWidgets('a list goes on with its next unread book', (tester) async {
      await open(tester, ListPage(session: session, id: 'l'));
      expect(find.text('Continue · Saga #2'), findsOneWidget);
      expect(find.text('Lost Issue #9 (1984)'), findsOneWidget);
      expect(find.textContaining('One entry isn’t in the library.'), findsOne);
      await tester.tap(find.byTooltip('List actions'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Change the order…'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Remove Saga #1'));
      await tester.pumpAndSettle();
      final entries = api.changed!['entries'] as List;
      expect([for (final e in entries.cast<Json>()) e['bookId']], ['', 'i2']);
    });

    testWidgets('a series, a list and an opened shelf can be kept ready', (
      tester,
    ) async {
      final chip = find.text('Keep the next few ready');
      await open(tester, SeriesPage(session: session, id: 's'));
      expect(chip, findsOneWidget);
      await open(tester, ListPage(session: session, id: 'l'));
      expect(chip, findsOneWidget);
      await open(tester, LibraryPage(session: session));
      expect(chip, findsNothing);
      await open(
        tester,
        LibraryPage(
          key: const ValueKey('opened'),
          session: session,
          choice: ShelfChoice.fromQuery(
            'pagesMax=100',
            title: 'Short ones',
            series: true,
          ),
        ),
      );
      expect(chip, findsNothing, reason: 'it shows series');
      await open(
        tester,
        LibraryPage(
          key: const ValueKey('books'),
          session: session,
          choice: ShelfChoice.fromQuery(
            'pagesMax=100',
            title: 'Short ones',
            series: false,
          ),
        ),
      );
      expect(chip, findsOneWidget);
    });

    testWidgets('statistics say what a month holds', (tester) async {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('dev.monterrey/device'),
        (call) async => 'Europe/Paris',
      );
      await open(tester, StatsPage(session: session));
      expect(find.text('books finished'), findsOneWidget);
      expect(find.text('Set a goal for ${DateTime.now().year}…'), findsOne);
      await tester.tap(find.bySemanticsLabel(RegExp('^${monthNames[2]}:')));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('${monthNames[2]}: 1h, 40 pages'),
        findsOneWidget,
      );
    });
  });
}

class _FakeApi extends MonterreyApi {
  _FakeApi() : super(Uri.parse('http://127.0.0.1:9'));
  final asked = <String>[];
  final put = <String, Json?>{};
  Json? changed;

  Json get _shelf => {
    'items': [for (var i = 1; i <= 2; i++) _issue(i).json],
  };

  @override
  Future<Json> home() async => {};

  @override
  Future<List<LibrarySummary>> libraries() async => const [
    LibrarySummary(id: 1, name: 'Comics', books: 3, kind: 'comics'),
  ];

  @override
  Future<Decades> decades({
    String? status,
    String? query,
    int? library,
    BookFilters filters = const BookFilters(),
  }) async => Decades.none;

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
    asked.add(ShelfChoice(filters: filters, status: status ?? '').query);
    return _shelf;
  }

  @override
  Future<List<HomeShelf>> homeShelves() async => [
    HomeShelf({
      'id': 'ondeck',
      'name': 'On deck',
      'books': [_issue(2).json],
    }),
    HomeShelf({
      'id': 'updated',
      'name': 'Recently updated series',
      'series': [
        {'id': 's', 'name': 'Saga', 'books': 3, 'new': 2, 'kind': 'comics'},
      ],
    }),
    HomeShelf({
      'id': 'filter:f',
      'name': 'Short ones',
      'query': 'pagesMax=100',
      'books': [_issue(1).json],
    }),
    HomeShelf({'id': 'gone', 'name': 'Hidden shelf', 'hidden': true}),
  ];

  @override
  Future<List<Json>> items(String kind, {bool deleted = false}) async => [];

  @override
  Future<({List<(String, int)> names, int total})> browse(
    String role, {
    String find = '',
    int limit = 100,
  }) async => (names: const <(String, int)>[], total: 0);

  @override
  Future<void> putItem(String kind, String id, Json? value, {int? at}) async {
    put[kind == 'filter' ? kind : '$kind/$id'] = value;
  }

  @override
  Future<SeriesDetail> seriesDetail(String id) async => seriesFrom(
    [_issue(1, status: 'finished'), _issue(2), _issue(4)],
    'Comics',
    'comics',
  );

  Json _list(Object? entries) => {
    'id': 'l',
    'name': 'Best of',
    'mine': true,
    'items': entries,
  };

  @override
  Future<ReadingList> list(String id) async => ReadingList(
    _list([
      {'bookId': 'i1', 'book': _issue(1, status: 'finished').json},
      {'series': 'Lost Issue', 'number': '9', 'year': '1984'},
      {'bookId': 'i2', 'book': _issue(2).json},
    ]),
  );

  @override
  Future<ReadingList> updateList(String id, Json change) async {
    changed = change;
    return ReadingList(_list(<Json>[]));
  }

  @override
  Future<ReadingStats> stats(int year, String zone) async => ReadingStats({
    'total': {'finished': 3, 'seconds': 3600, 'pages': 40},
    'days': [
      {'day': '$year-03-05', 'seconds': 3600, 'pages': 40},
    ],
  });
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
