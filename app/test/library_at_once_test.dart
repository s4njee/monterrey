import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monterrey/data/api.dart';
import 'package:monterrey/data/decades.dart';
import 'package:monterrey/data/filters.dart';
import 'package:monterrey/data/local_library.dart';
import 'package:monterrey/data/models.dart';
import 'package:monterrey/data/personal.dart';
import 'package:monterrey/data/saved_listings.dart';
import 'package:monterrey/data/series.dart';
import 'package:monterrey/data/session.dart';
import 'package:monterrey/pages/book_page.dart';
import 'package:monterrey/pages/library_page.dart';
import 'package:monterrey/pages/reader_page.dart';
import 'package:monterrey/pages/series_page.dart';
import 'package:monterrey/theme/paper_theme.dart';
import 'package:monterrey/ui/sized_image.dart';

/// The library shows at once (backlog B16.3), and covers decode at the size
/// shown (B16.4).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  Future<void> open(WidgetTester tester, Session session) => tester.pumpWidget(
    MaterialApp(
      key: UniqueKey(),
      theme: buildPaperTheme(PaperTheme.day),
      home: LibraryPage(session: session),
    ),
  );

  ScrollPosition shelf(WidgetTester tester) => tester
      .stateList<ScrollableState>(find.byType(Scrollable))
      .firstWhere((s) => s.axisDirection == AxisDirection.down)
      .position;

  testWidgets('a start shows the saved shelf before the server answers', (
    tester,
  ) async {
    final session = _FakeSession();
    await session.local.setSetting(session.account, 'libraryTab', '-1');
    final api = session.api! as _FakeApi;
    await open(tester, session);
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel(RegExp('Cover of Book 0')), findsWidgets);

    // The next start, with a server that takes its time.
    final answer = api.waiting = Completer<void>();
    api.first = 'New arrival';
    await open(tester, session);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.bySemanticsLabel(RegExp('Cover of Book 0')), findsWidgets);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    answer.complete();
    api.waiting = null;
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel(RegExp('Cover of New arrival')), findsWidgets);
  });

  testWidgets('closing a book finds the shelf where it was, without waiting '
      'for a sync', (tester) async {
    final session = _FakeSession();
    await session.local.setSetting(session.account, 'libraryTab', '-1');
    final api = session.api! as _FakeApi;
    await open(tester, session);
    await tester.pumpAndSettle();
    shelf(tester).jumpTo(400);
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(100, 300));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(BookPage), findsOneWidget);

    final answer = api.waiting = Completer<void>();
    session.syncing = answer.future.then((_) => true);
    tester.state<NavigatorState>(find.byType(Navigator)).pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(shelf(tester).pixels, 400);
    expect(find.bySemanticsLabel(RegExp('Cover of Book')), findsWidgets);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    answer.complete();
    api.waiting = null;
    await tester.pumpAndSettle();
    expect(shelf(tester).pixels, 400);
  });

  testWidgets('each library and tab shows as it was last seen, after a start '
      'too', (tester) async {
    final session = _FakeSession();
    await session.local.setSetting(session.account, 'libraryTab', '-1');
    final api = session.api! as _FakeApi;
    Finder cover(String title) =>
        find.bySemanticsLabel(RegExp('Cover of $title'));
    Future<void> choose(String name) async {
      await tester.tap(find.byTooltip('Choose a library'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(name).last);
      // Not settled: the server hasn't answered yet.
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    await open(tester, session);
    await tester.pumpAndSettle();
    await choose('Manga');
    await tester.pumpAndSettle();
    expect(cover('Library 2 book 0'), findsWidgets);
    await tester.tap(find.text('Reading'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('All'));
    await tester.pumpAndSettle();
    await session.listings.settled();

    for (final restarted in [false, true]) {
      if (restarted) session.restart();
      final answer = api.waiting = Completer<void>();
      if (restarted) await open(tester, session);
      await tester.pump(const Duration(milliseconds: 50));
      await choose('All libraries');
      expect(cover('Book 0'), findsWidgets, reason: 'restarted: $restarted');
      expect(find.byType(LinearProgressIndicator), findsNothing);
      await choose('Manga');
      expect(cover('Library 2 book 0'), findsWidgets);
      expect(cover('Book 0'), findsNothing);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      // A shelf never looked at still says that it's loading.
      await tester.tap(find.text('Finished'));
      await tester.pump(const Duration(milliseconds: 50));
      expect(cover('Library 2 book 0'), findsNothing);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      await tester.tap(find.text('All'));
      await tester.pump(const Duration(milliseconds: 50));
      expect(cover('Library 2 book 0'), findsWidgets);
      api.waiting = null;
      answer.complete();
      await tester.pumpAndSettle();
      expect(cover('Library 2 book 0'), findsWidgets);
    }
  });

  testWidgets('a series shows as it was last seen', (tester) async {
    final session = _FakeSession();
    final api = session.api! as _FakeApi;
    Future<void> openSeries() => tester.pumpWidget(
      MaterialApp(
        key: UniqueKey(),
        theme: buildPaperTheme(PaperTheme.day),
        home: SeriesPage(session: session, id: 's1'),
      ),
    );
    await openSeries();
    await tester.pumpAndSettle();
    expect(find.text('Tintin'), findsWidgets);
    await session.listings.settled();
    session.restart();
    final answer = api.waiting = Completer<void>();
    await openSeries();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('Tintin'), findsWidgets);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    answer.complete();
    await tester.pumpAndSettle();
  });

  test('the listings used last are kept, by account', () async {
    final local = LocalLibrary(Directory.systemTemp, NativeDatabase.memory());
    var account = 'ada';
    final listings = SavedListings(local, () => account);
    listings.save('first', {'n': -1});
    for (var i = 0; i < SavedListings.most; i++) {
      listings.save('shelf $i', {'n': i});
      if (i == 5) listings.save('shelf 0', {'n': 100});
    }
    await listings.settled();
    expect(listings.now('first'), isNull);
    final later = SavedListings(local, () => account);
    expect(await later.find('first'), isNull);
    expect(await later.find('shelf 0'), {'n': 100});
    expect(await later.find('shelf 1'), {'n': 1});
    account = 'ben';
    expect(later.now('shelf 0'), isNull);
    expect(await later.find('shelf 0'), isNull);
    await local.close();
  });

  testWidgets('a book left open when the system closed the app opens again, '
      'once', (tester) async {
    final session = _FakeSession();
    await session.keepOpen(session.account, Book(_FakeApi.book(4)));
    await open(tester, session);
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    final reader = tester.widget<ReaderPage>(find.byType(ReaderPage));
    expect(reader.book.id, 'b4');
    expect(await session.takeOpen(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
  });

  test('covers decode to cover their frame, never larger than they are', () {
    // Tall, wide and small covers in a 100 by 150 frame.
    expect(CoveringImage.target(1000, 1500, 100, 150), (100, 150));
    expect(CoveringImage.target(1500, 1000, 100, 150), (225, 150));
    expect(CoveringImage.target(80, 120, 100, 150), (80, 120));
    // Sizes go up in steps, so the size slider doesn't decode at each point.
    final image = MemoryImage(Uint8List(0));
    expect(
      CoveringImage.at(image, const Size(100, 150), 2),
      CoveringImage.at(image, const Size(103, 154), 2),
    );
  });
}

class _FakeSession extends Session {
  _FakeSession()
    : super(LocalLibrary(Directory.systemTemp, NativeDatabase.memory())) {
    api = _FakeApi();
  }

  Future<bool> syncing = Future.value(true);

  SavedListings? _listings;

  @override
  SavedListings get listings =>
      _listings ??= SavedListings(local, () => account);

  /// Forgets what's only in memory, as a new start does.
  void restart() => _listings = null;

  @override
  Future<bool> syncNow({bool flushProgress = false}) => syncing;

  @override
  Future<File?> cover(Book book, {bool large = false}) async => null;
}

class _FakeApi extends MonterreyApi {
  _FakeApi() : super(Uri.parse('http://127.0.0.1:9'));

  Completer<void>? waiting;
  String? first;

  static Json book(int i, {String? title}) => {
    'id': 'b$i',
    'title': title ?? 'Book $i',
    'author': 'Ann Author',
    'format': 'epub',
    'pageCount': 100,
    'file': {'size': 4},
  };

  Future<void> _answer() async => waiting?.future;

  @override
  Future<Book> detail(String id) async =>
      Book(book(int.parse(id.substring(1))));

  @override
  Future<Json> home() async {
    await _answer();
    return {'continueReading': null};
  }

  @override
  Future<List<HomeShelf>> homeShelves() async {
    await _answer();
    return const [];
  }

  @override
  Future<List<LibrarySummary>> libraries() async => [
    LibrarySummary.fromJson({'id': 1, 'name': 'Novels', 'kind': 'books'}),
    LibrarySummary.fromJson({'id': 2, 'name': 'Manga', 'kind': 'books'}),
  ];

  @override
  Future<SeriesDetail> seriesDetail(String id) async {
    await _answer();
    return SeriesDetail({
      'id': id,
      'name': 'Tintin',
      'kind': 'books',
      'books': 2,
      'items': [book(1), book(2)],
    });
  }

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
    await _answer();
    return {
      'items': [
        for (var i = 0; i < 60; i++)
          book(
            i,
            title: i == 0 && first != null
                ? first
                : library == null
                ? null
                : 'Library $library book $i',
          ),
      ],
    };
  }
}
