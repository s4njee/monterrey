// Pictures of the app's screens in both themes, at a tablet's and a phone's
// size (backlog B2.6), drawn from a server's recorded answers
// (tools/sample-library/record_screens.py; `make app-screens`).
// Update with: flutter test --update-goldens test/screens_golden_test.dart
@Tags(['golden'])
library;

import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monterrey/data/device_library.dart';
import 'package:monterrey/data/local_library.dart';
import 'package:monterrey/pages/reader_page.dart';
import 'package:monterrey/theme/paper_theme.dart';

import 'recorded_screens.dart';
import 'test_fonts.dart';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  setUpAll(loadAppFonts);

  Future<void> picture(
    WidgetTester tester,
    String name,
    Widget Function() page,
  ) async {
    // flutter_test draws shadows as solid blocks by default; render real ones.
    debugDisableShadows = false;
    addTearDown(tester.view.reset);
    tester.view.devicePixelRatio = 1;
    var first = true;
    for (final (theme, paper) in [
      ('paper', PaperTheme.day),
      ('night', PaperTheme.night),
    ]) {
      for (final (device, size) in [
        ('tablet', const Size(744, 1133)), // an iPad mini
        ('phone', const Size(390, 844)),
      ]) {
        tester.view.physicalSize = size;
        await tester.pumpWidget(
          MaterialApp(
            key: UniqueKey(),
            debugShowCheckedModeBanner: false,
            theme: buildPaperTheme(paper),
            home: page(),
          ),
        );
        // The first time, every cover is still to be fetched.
        await settle(tester, rounds: first ? 40 : 12);
        first = false;
        expect(tester.takeException(), isNull);
        await expectLater(
          find.byType(MaterialApp),
          matchesGoldenFile('goldens/screens/${name}_${theme}_$device.png'),
        );
      }
    }
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 3));
    debugDisableShadows = true;
  }

  for (final MapEntry(key: name, value: page) in recordedScreens.entries) {
    testWidgets(name, (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      final root = Directory.systemTemp.createTempSync('monterrey-screens-');
      final local = LocalLibrary(root, NativeDatabase.memory());
      final server = RecordedServer();
      late final RecordedReader session;
      await tester.runAsync(() async {
        session = await recordedReader(local, server);
        if (name == 'shelf') {
          await local.setSetting(session.account, 'libraryTab', '-1');
        }
        session.lastSyncedAt = DateTime(2026, 12, 22, 9).millisecondsSinceEpoch;
      });
      await picture(tester, name, () => page(session));
      expect(server.missing, isEmpty, reason: 'answers to record');
      session.dispose();
      await tester.runAsync(local.close);
      root.deleteSync(recursive: true);
    });
  }

  testWidgets('comic', (tester) async {
    FlutterSecureStorage.setMockInitialValues({});
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (_) async => null,
    );
    final root = Directory.systemTemp.createTempSync('monterrey-screens-');
    final local = LocalLibrary(root, NativeDatabase.memory());
    final device = DeviceLibrary(local);
    final book = await tester.runAsync(() async {
      await device.initialize();
      return device.add(
        '../desktop/core/tests/fixtures/low-limit.cbz',
        'Nine pages.cbz',
      );
    });
    await picture(
      tester,
      'comic',
      () => ReaderPage(session: device, book: book!),
    );
    device.dispose();
    await tester.runAsync(local.close);
    root.deleteSync(recursive: true);
  });
}
