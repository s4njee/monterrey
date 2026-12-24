import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monterrey/data/api.dart';
import 'package:monterrey/data/catalogs.dart';
import 'package:monterrey/data/device_library.dart';
import 'package:monterrey/data/local_library.dart';
import 'package:monterrey/data/streamed_comics.dart';
import 'package:monterrey/pages/reader_page.dart';
import 'package:monterrey/reader/reader_keys.dart';
import 'package:monterrey/theme/paper_theme.dart';
import 'package:monterrey/ui/mark_corner.dart';

import 'test_fonts.dart';

/// The reader itself, with a comic kept on this device.
void main() {
  setUpAll(loadAppFonts);

  late Directory root;
  late LocalLibrary local;
  late DeviceLibrary device;

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    root = Directory.systemTemp.createTempSync('monterrey-reader-');
    local = LocalLibrary(root, NativeDatabase.memory());
    device = DeviceLibrary(local);
  });
  tearDown(() async {
    device.dispose();
    await local.close();
    root.deleteSync(recursive: true);
  });

  /// Lets files and pictures load, which a test's own clock doesn't.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  testWidgets('the footer says what was chosen, and a marked page has its '
      'sign', (tester) async {
    tester.view.physicalSize = const Size(420, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (_) async => null,
    );
    final book = await tester.runAsync(() async {
      await device.initialize();
      return device.add(
        '../desktop/core/tests/fixtures/nested.cbz',
        'Nested.cbz',
      );
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: buildPaperTheme(PaperTheme.day),
        home: ReaderPage(session: device, book: book!),
      ),
    );
    await settle(tester);
    final pages = book.pageCount;
    expect(find.text('Page 1 of $pages'), findsOneWidget);

    // Pages left, the percentage, nothing, and around again (B4.5).
    final left = pages == 2 ? '1 page left' : '${pages - 1} pages left';
    await tester.tap(find.text(left));
    await settle(tester);
    final percent = find.textContaining('%');
    expect(percent, findsOneWidget);
    expect(device.readerFooter?.name, 'percent');
    await tester.tap(percent);
    await settle(tester);
    expect(find.text('Page 1 of $pages'), findsNothing);
    expect(
      await tester.runAsync(
        () => local.setting(device.account, 'readerFooter'),
      ),
      'none',
    );
    await tester.tap(find.bySemanticsLabel('Place in the book'));
    await settle(tester);
    expect(find.text(left), findsOneWidget);

    // A sign in the corner while the page is marked (B4.2).
    expect(find.byType(MarkCorner), findsNothing);
    await tester.tap(find.byTooltip('Bookmark this page'));
    await settle(tester);
    expect(find.byType(MarkCorner), findsOneWidget);
    expect(find.bySemanticsLabel('This page is bookmarked'), findsOneWidget);
    await tester.tap(find.byTooltip('Remove bookmark'));
    await settle(tester);
    expect(find.byType(MarkCorner), findsNothing);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 3)); // the comic's file closes
    await settle(tester);
  });

  // The web reader's own test of this, with an EPUB and a PDF too, is
  // web/e2e/place-holds.mjs. Readium's views don't run in these tests.
  testWidgets('a comic stays on its page through 20 turns of the device and '
      'openings of the settings (B2.3)', (tester) async {
    const upright = Size(820, 1180), sideways = Size(1180, 820);
    tester.view.physicalSize = upright;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (_) async => null,
    );
    final book = await tester.runAsync(() async {
      await device.initialize();
      return device.add(
        '../desktop/core/tests/fixtures/low-limit.cbz',
        'Nine pages.cbz',
      );
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: buildPaperTheme(PaperTheme.day),
        home: ReaderPage(session: device, book: book!),
      ),
    );
    await settle(tester);
    for (var i = 0; i < 4; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await settle(tester);
    }
    String shown() => tester
        .widget<Text>(find.textContaining(RegExp(r'^Page(s)? \d')).first)
        .data!;
    final before = shown();
    expect(before, 'Page 5 of 9');

    for (var round = 1; round <= 20; round++) {
      tester.view.physicalSize = sideways;
      await settle(tester);
      expect(shown(), contains('5'), reason: 'round $round, sideways');
      await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
      await settle(tester);
      expect(find.text('Reading settings'), findsOneWidget);
      expect(shown(), contains('5'), reason: 'round $round, settings open');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle(tester);
      expect(shown(), contains('5'), reason: 'round $round, settings closed');
      tester.view.physicalSize = upright;
      await settle(tester);
      expect(shown(), before, reason: 'round $round, upright');
    }

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 3)); // the comic's file closes
    await settle(tester);
  });

  testWidgets('a catalog’s comic streams, and is kept at the same page', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(420, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (_) async => null,
    );
    final api = _Pages();
    final entry = CatalogEntry.fromJson({
      'title': 'Saga',
      'pages': <String, dynamic>{'href': 'sealed', 'count': 3, 'at': 1},
    });
    final streams = StreamedComics(device);
    addTearDown(streams.dispose);
    await tester.runAsync(() async {
      await device.open();
      await streams.open();
    });
    final book = streamedBook('k', entry);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildPaperTheme(PaperTheme.day),
        home: ReaderPage(
          session: streams,
          book: book,
          streamed: StreamedPages(api, 'k', 'sealed', 3),
          keep: () async {
            final kept = await device.add(
              '../desktop/core/tests/fixtures/nested.cbz',
              'Saga.cbz',
            );
            return (device, kept);
          },
        ),
      ),
    );
    await settle(tester);
    expect(find.text('Page 2 of 3'), findsOneWidget); // where its server had it
    expect(api.asked, contains('/api/catalogs/k/pages/1?url=sealed&w=1600'));
    expect(find.byTooltip('Bookmark this page'), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await settle(tester);
    expect(find.text('Page 1 of 3'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await settle(tester);

    await tester.tapAt(const Offset(210, 400)); // the controls come back
    await settle(tester);
    await tester.tap(find.byTooltip('Download to keep'));
    for (
      var i = 0;
      i < 20 && find.byTooltip('Bookmark this page').evaluate().isEmpty;
      i++
    ) {
      await settle(tester); // the file is read and copied
    }
    expect(find.byTooltip('Download to keep'), findsNothing);
    final kept = device.books.single;
    expect(find.text('Page 2 of ${kept.pageCount}'), findsOneWidget);
    expect(streams.withLocalState(book).locator?['href'], 'page-2');

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 3)); // the comic's file closes
    await settle(tester);
  });

  testWidgets('nothing fires while typing beside the page', (tester) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (_) async => null,
    );
    final book = await tester.runAsync(() async {
      await device.initialize();
      final book = await device.add(
        '../desktop/core/tests/fixtures/low-limit.cbz',
        'Nine pages.cbz',
      );
      await device.savePageNote(device.account, book.id, {
        'href': 'page-1',
        'type': 'image/jpeg',
        'locations': {'position': 1},
      }, 'A note');
      return book;
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: buildPaperTheme(PaperTheme.day),
        home: ReaderPage(session: device, book: book!),
      ),
    );
    await settle(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyN);
    await settle(tester);
    final field = find.widgetWithText(TextFormField, 'Search notes');
    await tester.tap(field);
    await settle(tester);

    /// What the reader shows: its pages, and what's open.
    List<String> shown() => [
      for (final text in tester.widgetList<Text>(find.byType(Text)))
        text.data ?? '',
    ];
    final before = shown();
    for (final shortcut in readerShortcuts(
      rtl: false,
      text: true,
      ruler: true,
      rolls: true,
    )) {
      if (shortcut.command == ReaderCommand.close ||
          shortcut.command == ReaderCommand.search && shortcut.primary) {
        continue; // these are meant to
      }
      if (shortcut.shift) {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      }
      if (shortcut.primary) {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      }
      await tester.sendKeyEvent(shortcut.key);
      if (shortcut.primary) {
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      }
      if (shortcut.shift) {
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      }
      await settle(tester);
      expect(shown(), before, reason: '${shortcut.name}: ${shortcut.command}');
    }

    // Esc closes the panel, and the keys are the reader's again.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(tester);
    expect(field, findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await settle(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await settle(tester);
    expect(shown(), isNot(before));

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 3)); // the comic's file closes
    await settle(tester);
  });
}

class _Pages extends MonterreyApi {
  _Pages() : super(Uri.parse('http://127.0.0.1:9'));
  final asked = <String>[];

  @override
  Future<Uint8List> bytes(String path) async {
    asked.add(path);
    return File('../web/public/favicon.png').readAsBytesSync();
  }
}
