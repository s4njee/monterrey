import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monterrey/data/device_library.dart';
import 'package:monterrey/data/filters.dart';
import 'package:monterrey/data/local_library.dart';
import 'package:monterrey/data/models.dart';
import 'package:monterrey/data/session.dart';
import 'package:monterrey/pages/all_notes_page.dart';
import 'package:monterrey/pages/book_page.dart';
import 'package:monterrey/pages/book_search_sheet.dart';
import 'package:monterrey/pages/browse_page.dart';
import 'package:monterrey/pages/catalogs_page.dart';
import 'package:monterrey/pages/change_password_page.dart';
import 'package:monterrey/pages/comic_bookmarks_page.dart';
import 'package:monterrey/pages/connect_page.dart';
import 'package:monterrey/pages/device_shelf.dart';
import 'package:monterrey/pages/devices_page.dart';
import 'package:monterrey/pages/filter_sheet.dart';
import 'package:monterrey/pages/join_page.dart';
import 'package:monterrey/pages/library_page.dart';
import 'package:monterrey/pages/lists_page.dart';
import 'package:monterrey/pages/manga_page.dart';
import 'package:monterrey/pages/private_page.dart';
import 'package:monterrey/pages/reader_page.dart';
import 'package:monterrey/pages/reading_marks_sheet.dart';
import 'package:monterrey/pages/reading_settings_sheet.dart';
import 'package:monterrey/pages/series_page.dart';
import 'package:monterrey/pages/servers_page.dart';
import 'package:monterrey/pages/settings_page.dart';
import 'package:monterrey/pages/stats_page.dart';
import 'package:monterrey/pages/word_panel.dart';
import 'package:monterrey/pages/words_page.dart';
import 'package:monterrey/reader/epub_engine.dart';
import 'package:monterrey/reader/reading_aids.dart';
import 'package:monterrey/reader/spreads.dart';
import 'package:monterrey/theme/paper_theme.dart';

import 'test_fonts.dart';

/// Every screen for screen readers, large text and small phones (B15.1, B15.2).
///
/// The screens show what a real server answered, kept in fixtures/server.json. To record it again,
/// start a disposable server with make_fixtures.py's books and some notes, lists and words in it:
///
///   MONTERREY_RECORD=http://127.0.0.1:18090 flutter test test/accessibility_test.dart
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final record = Platform.environment['MONTERREY_RECORD'];
  late _Server server;
  late Directory root;
  late LocalLibrary local, own;
  late Session session;
  late DeviceLibrary device;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadAppFonts();
    HttpOverrides.global = null; // the server below is on this machine
    server = await _Server.start(record);
    FlutterSecureStorage.setMockInitialValues({});
    root = Directory.systemTemp.createTempSync('monterrey-accessibility-');
    local = LocalLibrary(root, NativeDatabase.memory());
    session = Session(local);
    await session.initialize();
    await session.connect('http://127.0.0.1:${server.port}');
    await session.signIn('ada', 'a disposable password', deviceName: 'Test');
    await session.syncNow();
    own = LocalLibrary(
      Directory('${root.path}/device')..createSync(),
      NativeDatabase.memory(),
    );
    device = DeviceLibrary(own);
    await device.open();
    await device.add('../desktop/core/tests/fixtures/nested.cbz', 'Nested.cbz');
  });
  // Each screen gets a session of its own: one that's shared would still be
  // syncing when a test ends.
  setUp(() async {
    session = Session(local);
    await session.initialize();
  });
  tearDownAll(() async {
    device.dispose();
    await local.close();
    await own.close();
    await server.stop();
    root.deleteSync(recursive: true);
  });

  Future<Book> book(String title) async => Book(
    ((await session.api!.books())['items'] as List).cast<Json>().firstWhere(
      (book) => book['title'] == title,
    ),
  );

  // A book's name and who wrote it may be cut short on a shelf: the whole of
  // each is on the book's own page, and read out.
  late Set<String> titles;
  setUpAll(() async {
    final books = [
      for (final book
          in ((await session.api!.books())['items'] as List).cast<Json>())
        Book(book),
      ...await device.offlineBooks(),
    ];
    titles = {
      for (final book in books) ...[
        book.title,
        book.author,
        book.author.toUpperCase(),
        '${book.author} · ${book.json['year']}',
      ],
    };
    session.dispose();
  });

  final screens = <String, Future<Widget> Function()>{
    'library': () async => LibraryPage(session: session),
    'book': () async =>
        BookPage(session: session, summary: await book('Notes and Links')),
    'comic': () async =>
        BookPage(session: session, summary: await book('Sample Series #2')),
    'series': () async => SeriesPage(
      session: session,
      id: (await book('Sample Series #2')).json['seriesId'] as String,
    ),
    'browse': () async => BrowsePage(session: session),
    'lists': () async => ListsPage(session: session),
    'list': () async =>
        ListPage(session: session, id: (await session.api!.lists()).first.id),
    'notes': () async => AllNotesPage(session: session),
    'page notes': () async => ComicBookmarksPage(session: session),
    'words': () async => WordsPage(session: session),
    'statistics': () async => StatsPage(session: session),
    'manga': () async => MangaPage(session: session),
    'catalogs': () async => CatalogsPage(session: session),
    'settings': () async => SettingsPage(session: session),
    'devices': () async => DevicesPage(session: session),
    'password': () async => ChangePasswordPage(session: session),
    'private': () async => PrivatePage(session: session),
    'servers': () async => ServersPage(session: session),
    'sign in': () async => ConnectPage(session: session, signIn: true),
    'connect': () async => ConnectPage(session: session),
    'invite': () async => JoinPage(session: session),
    'filters': () async => _Sheet(
      FilterSheet(
        session: session,
        filters: const BookFilters(),
        status: '',
        query: (_, _) => '',
        series: false,
        onChange: (_, _) {},
        onOpen: (_) {},
      ),
    ),
    'reading settings': () async =>
        _Sheet(ReadingSettingsSheet(session: session, appNight: false)),
    'reading settings with the ruler and scrolling': () async {
      await session.setRulerLines(3);
      return _Sheet(
        ReadingSettingsSheet(
          session: session,
          appNight: false,
          epub: EpubEngine(
            book: await book('Notes and Links'),
            controls: ValueNotifier(false),
            changed: (_) {},
            failed: (_) {},
            selected: (_, _, _) {},
            highlightTapped: (_) {},
            pages: PageChoice.auto,
            pagesChanged: (_) {},
          ),
        ),
      );
    },
    'automatic scrolling': () async => Scaffold(
      body: Center(
        child: Builder(
          builder: (context) => AutoScrollBar(
            speed: 4,
            setSpeed: (_) {},
            roll: (_) async => Rolling.on,
            onward: () async {},
            held: () => false,
            colors: context.colors,
          ),
        ),
      ),
    ),
    'reading marks': () async => _Sheet(
      ReadingMarksSheet(
        session: session,
        book: await session.api!.detail((await book('Notes and Links')).id),
        onOpen: (_) {},
      ),
    ),
    'highlights': () async => _Sheet(
      ReadingMarksSheet(
        session: session,
        book: await session.api!.detail((await book('Notes and Links')).id),
        onOpen: (_) {},
        initialTab: ReadingMarksTab.quotes,
      ),
    ),
    'search in a book': () async =>
        _Sheet(BookSearchSheet(search: (_) async => const [])),
    'a word': () async => _Sheet(
      WordPanel(
        session: session,
        bookId: (await book('Notes and Links')).id,
        term: 'silted',
        sentence: 'Nobody had corrected it since the harbour silted up.',
        elsewhere: 'Wiktionary',
        translate: false,
      ),
    ),
    'reader': () async =>
        ReaderPage(session: device, book: (await device.offlineBooks()).first),
    'on this device': () async =>
        DeviceShelfPage(device: device, session: session),
  };

  /// Lets answers and pictures arrive, which a test's own clock doesn't.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  /// Lets what a closed page left behind run out: answers still on their way,
  /// and the timers of the network and of saving the place.
  Future<void> finish(WidgetTester tester) async {
    session.dispose();
    for (var i = 0; i < 3; i++) {
      await settle(tester);
      await tester.pump(const Duration(seconds: 31));
    }
  }

  for (final MapEntry(key: name, value: make) in screens.entries) {
    // An iPhone SE of 2016, and one of 2022 with text twice the size.
    for (final (size, text) in [
      (const Size(320, 568), 1.0),
      (const Size(375, 667), 2.0),
    ]) {
      testWidgets('$name at ${size.width.round()} wide and ${text}x text', (
        tester,
      ) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        tester.platformDispatcher.textScaleFactorTestValue = text;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearAllTestValues);
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          (_) async => null,
        );
        final problems = <String>{};
        final thrown = FlutterError.onError;
        FlutterError.onError = (details) =>
            problems.add(details.toString().split('\n').take(12).join('\n'));
        final semantics = tester.ensureSemantics();
        final page = (await tester.runAsync(make))!;
        await tester.pumpWidget(
          MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: buildPaperTheme(PaperTheme.day),
            home: page,
          ),
        );
        await settle(tester);
        for (var screen = 0; screen < 40; screen++) {
          problems.addAll(_look(tester, titles));
          final scroll = _scrollable(tester);
          if (scroll == null ||
              scroll.position.pixels >= scroll.position.maxScrollExtent) {
            break;
          }
          scroll.position.jumpTo(
            (scroll.position.pixels + size.height * 0.6).clamp(
              0,
              scroll.position.maxScrollExtent,
            ),
          );
          await settle(tester);
        }
        semantics.dispose();
        FlutterError.onError = thrown;
        await tester.pumpWidget(const SizedBox());
        await finish(tester);
        expect(problems, isEmpty, reason: problems.join('\n'));
      });
    }
  }

  testWidgets('a screen reader reads a book page to page', (tester) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(accessibleNavigation: true);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (_) async => null,
    );
    final semantics = tester.ensureSemantics();
    final book = (await tester.runAsync(device.offlineBooks))!.first;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildPaperTheme(PaperTheme.day),
        home: ReaderPage(session: device, book: book),
      ),
    );
    await settle(tester);
    tester.takeAnnouncements();
    final pages = (book.json['pageCount'] as num).toInt();
    final page = find.bySemanticsLabel('Page 1 of $pages');
    expect(page, findsWidgets);

    await tester.tap(find.byTooltip('Next page'));
    await settle(tester);
    expect(
      tester.takeAnnouncements().map((said) => said.message),
      contains('Page 2 of $pages'),
    );
    // The controls are still there to be found.
    await tester.tap(find.byTooltip('Previous page'));
    await settle(tester);
    expect(
      tester.takeAnnouncements().map((said) => said.message),
      contains('Page 1 of $pages'),
    );
    // And so does swiping up on the page itself.
    tester.semantics.increase(
      find.semantics.byPredicate(
        (node) =>
            node.label == 'Page 1 of $pages' &&
            node.getSemanticsData().hasAction(SemanticsAction.increase),
      ),
    );
    await settle(tester);
    expect(
      tester.takeAnnouncements().map((said) => said.message),
      contains('Page 2 of $pages'),
    );
    semantics.dispose();
    await tester.pumpWidget(const SizedBox());
    await finish(tester);
  });
}

/// A panel as it opens over a page.
class _Sheet extends StatefulWidget {
  const _Sheet(this.child);

  final Widget child;

  @override
  State<_Sheet> createState() => _SheetState();
}

class _SheetState extends State<_Sheet> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        builder: (_) => widget.child,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => const Scaffold();
}

/// The page's own scrolling, down it.
ScrollableState? _scrollable(WidgetTester tester) {
  ScrollableState? biggest;
  for (final state in tester.stateList<ScrollableState>(
    find.byType(Scrollable),
  )) {
    if (state.position.axis != Axis.vertical ||
        !state.position.hasContentDimensions) {
      continue;
    }
    if (biggest == null ||
        state.position.viewportDimension > biggest.position.viewportDimension) {
      biggest = state;
    }
  }
  return biggest;
}

/// What a screen reader would find wrong on what's showing.
Iterable<String> _look(WidgetTester tester, Set<String> titles) sync* {
  final view = Offset.zero & tester.view.physicalSize;
  final nodes = <(SemanticsNode, Rect)>[];
  void visit(SemanticsNode node, Matrix4 at) {
    final here = at.clone();
    if (node.transform case final own?) here.multiply(own);
    nodes.add((node, MatrixUtils.transformRect(here, node.rect)));
    if (node.mergeAllDescendantsIntoThisNode) return; // read as one
    node.visitChildren((child) {
      visit(child, here);
      return true;
    });
  }

  // ignore: deprecated_member_use
  visit(
    tester.binding.renderViews.first.owner!.semanticsOwner!.rootSemanticsNode!,
    Matrix4.identity(),
  );
  for (final (node, box) in nodes) {
    final data = node.getSemanticsData();
    final flags = data.flagsCollection;
    if (flags.isHidden || !box.overlaps(view)) continue;
    final acts =
        data.hasAction(SemanticsAction.tap) ||
        data.hasAction(SemanticsAction.increase);
    if (!acts) continue;
    final said = [
      data.label,
      data.tooltip,
      if (!flags.isTextField) data.value,
      data.hint,
    ].join(' ').trim();
    if (said.isEmpty) {
      yield 'no name on a control at $box';
    }
    // Not what's half under the edge of a list.
    final whole =
        box.height > 8 &&
        box.left > 1 &&
        box.right < view.right - 1 &&
        box.top > 64 &&
        box.bottom < view.bottom - 8;
    if (whole && (box.width < 24 || box.height < 24)) {
      yield 'only ${box.width.round()}×${box.height.round()}: "$said"';
    }
  }
  // Words cut short. A title may be, where the whole of it is on its own page.
  for (final render
      in tester.allRenderObjects.whereType<RenderParagraph>().toSet()) {
    final words = render.text.toPlainText();
    final fades =
        !render.softWrap &&
        render.getMaxIntrinsicWidth(double.infinity) > render.size.width + 1;
    if ((render.didExceedMaxLines || fades) && !titles.contains(words)) {
      yield 'cut short: "$words"';
    }
  }
}

/// Answers as a real server did.
class _Server {
  _Server._(this._http, this._from, this._kept);

  final HttpServer _http;
  final String? _from;
  final Map<String, dynamic> _kept;
  static final _file = File('test/fixtures/server.json');

  int get port => _http.port;

  static Future<_Server> start(String? from) async {
    final server = _Server._(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
      from,
      from == null
          ? jsonDecode(_file.readAsStringSync()) as Map<String, dynamic>
          : {},
    );
    server._http.listen(server._answer);
    return server;
  }

  Future<void> stop() async {
    await _http.close(force: true);
    if (_from != null) {
      _file.writeAsStringSync(
        '${const JsonEncoder.withIndent(' ').convert(_kept)}\n',
      );
    }
  }

  Future<void> _answer(HttpRequest request) async {
    final body = await request.fold<List<int>>(
      [],
      (all, part) => all..addAll(part),
    );
    final path = request.uri.path;
    // Times and years in a query change; the last answer for the path does.
    final key = '${request.method} $path';
    var kept = _kept[key] as Map<String, dynamic>?;
    if (_from case final from?) {
      final client = HttpClient()..findProxy = (_) => 'DIRECT';
      final ask = await client.openUrl(
        request.method,
        Uri.parse('$from${request.uri}'),
      );
      for (final name in ['authorization', 'content-type']) {
        if (request.headers.value(name) case final value?) {
          ask.headers.set(name, value);
        }
      }
      ask.add(body);
      final answer = await ask.close();
      final bytes = await answer.fold<List<int>>(
        [],
        (all, part) => all..addAll(part),
      );
      client.close();
      Object? data;
      try {
        data = jsonDecode(utf8.decode(bytes));
      } on FormatException {
        // "ok" from /healthz, or a picture.
        data = bytes.length < 20 ? {'plain': utf8.decode(bytes)} : null;
      }
      kept = {'status': answer.statusCode, 'data': data};
      // Covers are drawn by the app where the server has none.
      // Sync's first answer has it all, and later ones what's new since.
      if (!path.contains('/cover') && path != '/api/sync') _kept[key] = kept;
      if (path == '/api/sync') _kept.putIfAbsent(key, () => kept);
    }
    request.response.statusCode = kept?['status'] as int? ?? 404;
    request.response
      ..persistentConnection = false
      ..headers.contentType = ContentType.json;
    final data = kept?['data'];
    request.response.write(
      data is Map && data.containsKey('plain')
          ? data['plain']
          : jsonEncode(data),
    );
    await request.response.close();
  }
}
