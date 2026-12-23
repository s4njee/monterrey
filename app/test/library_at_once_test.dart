import 'dart:async';
import 'dart:convert';
import 'dart:io';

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
import 'package:monterrey/data/session.dart';
import 'package:monterrey/pages/book_page.dart';
import 'package:monterrey/pages/library_page.dart';
import 'package:monterrey/pages/reader_page.dart';
import 'package:monterrey/theme/paper_theme.dart';
import 'package:monterrey/ui/sized_image.dart';

/// The library shows at once (backlog B16.3), and covers decode at the size
/// shown (B16.4).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  Future<void> open(WidgetTester tester, Session session) =>
      tester.pumpWidget(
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
    final image = MemoryImage(base64Decode(''));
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
  Future<Json> detail(String id) async =>
      book(int.parse(id.substring(1))) as dynamic;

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
  Future<List<LibrarySummary>> libraries() async => const [];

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
        for (var i = 0; i < 60; i++) book(i, title: i == 0 ? first : null),
      ],
    };
  }
}
