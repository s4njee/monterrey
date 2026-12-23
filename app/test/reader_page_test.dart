import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monterrey/data/device_library.dart';
import 'package:monterrey/data/local_library.dart';
import 'package:monterrey/pages/reader_page.dart';
import 'package:monterrey/theme/paper_theme.dart';
import 'package:monterrey/ui/mark_corner.dart';

/// The reader itself, with a comic kept on this device.
void main() {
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
}
