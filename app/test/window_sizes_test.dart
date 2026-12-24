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
import 'package:monterrey/reader/comic_engine.dart';
import 'package:monterrey/reader/spreads.dart';
import 'package:monterrey/theme/paper_theme.dart';

import 'recorded_screens.dart';
import 'test_fonts.dart';

/// Every screen in windows of all sizes (B5.6): Split View and Stage Manager
/// on an iPad, split screen and small windows on Android. One window is
/// resized through them all, as a reader would drag it, then again with large
/// text and with the keyboard up.
const _windows = [
  Size(1366, 1024), // a large iPad
  Size(981, 1024), // two thirds of it
  Size(678, 1024), // half
  Size(375, 1024), // a third
  Size(320, 480), // Stage Manager's smallest, about
  Size(1000, 480), // wide and low: a panel beside the page
  Size(800, 300), // half of an Android tablet, stacked
  Size(412, 420), // half of a phone, stacked
  Size(844, 390), // a phone on its side
  Size(280, 653), // a folded phone
  Size(744, 1133),
];

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  setUpAll(loadAppFonts);

  /// Resizes the window through every size, at the usual text size, at a large
  /// one and with the keyboard up, and says what didn't fit.
  Future<void> resize(
    WidgetTester tester,
    Widget page, {
    List<Size> windows = _windows,
    Future<void> Function()? open,
    void Function(Size window, String at)? each,
  }) async {
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    tester.view.devicePixelRatio = 1;
    final wrong = <String>{};
    var at = '';
    final report = FlutterError.onError;
    FlutterError.onError = (details) {
      final place = RegExp(r'lib/[\w/]+\.dart:\d+')
          .firstMatch(details.toString())
          ?.group(0);
      wrong.add('$at: ${details.exceptionAsString().split('\n').first} $place');
    };
    try {
      tester.view.physicalSize = windows.first;
      await tester.pumpWidget(
        MaterialApp(theme: buildPaperTheme(PaperTheme.day), home: page),
      );
      await settle(tester, rounds: 40);
      await open?.call();
      await settle(tester, rounds: 3);
      for (final (scale, keyboard) in [(1.0, 0.0), (1.6, 0.0), (1.0, 0.45)]) {
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        for (final window in windows) {
          // Half a tablet's screen, stacked: the keyboard covers the other app.
          if (keyboard > 0 && window.height < 390) continue;
          at =
              '${window.width.round()}x${window.height.round()} text $scale${keyboard > 0 ? ', keyboard' : ''}';
          tester.view.viewInsets = FakeViewPadding(
            bottom: window.height * keyboard,
          );
          tester.view.physicalSize = window;
          await settle(tester, rounds: 3);
          each?.call(window, at);
        }
      }
    } finally {
      FlutterError.onError = report;
    }
    expect(wrong, isEmpty, reason: wrong.join('\n'));
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 3));
  }

  for (final MapEntry(key: name, value: page) in recordedScreens.entries) {
    testWidgets(name, (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      final root = Directory.systemTemp.createTempSync('monterrey-windows-');
      final local = LocalLibrary(root, NativeDatabase.memory());
      late final RecordedReader session;
      await tester.runAsync(() async {
        session = await recordedReader(local, RecordedServer());
        if (name == 'shelf') {
          await local.setSetting(session.account, 'libraryTab', '-1');
        }
      });
      await resize(tester, page(session));
      session.dispose();
      await tester.runAsync(local.close);
      root.deleteSync(recursive: true);
    });
  }

  /// The reader, with a comic of nine pages.
  Future<void> comic(
    WidgetTester tester,
    Future<void> Function(Widget page) read,
  ) async {
    FlutterSecureStorage.setMockInitialValues({});
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (_) async => null,
    );
    final root = Directory.systemTemp.createTempSync('monterrey-windows-');
    final local = LocalLibrary(root, NativeDatabase.memory());
    final device = DeviceLibrary(local);
    final book = await tester.runAsync(() async {
      await device.initialize();
      return device.add(
        '../desktop/core/tests/fixtures/low-limit.cbz',
        'Nine pages.cbz',
      );
    });
    await read(ReaderPage(session: device, book: book!));
    device.dispose();
    await tester.runAsync(local.close);
    root.deleteSync(recursive: true);
  }

  testWidgets('a comic, which stays at its page', (tester) async {
    await comic(
      tester,
      (page) => resize(
        tester,
        page,
        open: () async {
          for (var i = 0; i < 3; i++) {
            await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
            await settle(tester, rounds: 3);
          }
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        },
        each: (window, at) {
          expect(_pages(tester), contains(6), reason: at);
          expect(
            _pages(tester),
            hasLength(spreadWindow(window) ? 2 : 1),
            reason: at,
          );
        },
      ),
    );
  });

  // Beside the page where there's room, and over it where there isn't.
  final beside = [
    for (final window in _windows)
      if (window.width >= 1000) window,
  ];
  final over = [
    for (final window in _windows)
      if (window.width < 1000) window,
  ];
  for (final (name, key, shift) in [
    ('settings', LogicalKeyboardKey.keyA, false),
    ('contents and marks', LogicalKeyboardKey.keyB, false),
    ('notes', LogicalKeyboardKey.keyN, false),
    ('go to a page', LogicalKeyboardKey.keyG, false),
    ('shortcuts', LogicalKeyboardKey.slash, true),
  ]) {
    for (final (where, windows) in [
      ('a wide window', beside),
      ('a small window', over),
      ('one that changes', _windows),
    ]) {
      testWidgets('a comic with its $name open in $where', (tester) async {
        await comic(
          tester,
          (page) => resize(
            tester,
            page,
            windows: windows,
            open: () async {
              if (shift) {
                await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
              }
              await tester.sendKeyEvent(key);
              if (shift) {
                await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
              }
            },
          ),
        );
      });
    }
  }
}

/// The pages of the comic on the screen.
List<int> _pages(WidgetTester tester) => [
  for (final image in tester.widgetList<ComicImage>(
    find.descendant(
      of: find.byType(InteractiveViewer).hitTestable(),
      matching: find.byType(ComicImage),
    ),
  ))
    image.index + 1,
];
