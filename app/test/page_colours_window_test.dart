import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monterrey/data/local_library.dart';
import 'package:monterrey/data/page_schedule.dart';
import 'package:monterrey/data/reading_settings.dart';
import 'package:monterrey/data/session.dart';
import 'package:monterrey/pages/page_colour_controls.dart';
import 'package:monterrey/theme/paper_theme.dart';

/// The Page colours window and the schedule's clock in the reader (B3.8).
void main() {
  late Directory root;
  late LocalLibrary local;
  late Session session;
  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    root = await Directory.systemTemp.createTemp('monterrey-colours');
    local = LocalLibrary(root, NativeDatabase.memory());
    session = Session(local);
  });
  tearDown(() async {
    session.dispose();
    await local.close();
    await root.delete(recursive: true);
  });

  testWidgets('editing colours in the window picks Custom; Done closes it', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildPaperTheme(PaperTheme.day),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () =>
                showPageColours(context, session: session, appNight: false),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('Page colours'), findsOneWidget);
    await tester.runAsync(() async {
      await tester.enterText(
        find.byKey(const ValueKey('custom-hex')),
        '#203040',
      );
    });
    await tester.pump();
    expect(session.reading.pageTheme, PageTheme.custom);
    expect(session.reading.pageColors.bg, const Color(0xFF203040));
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    expect(find.text('Page colours'), findsNothing);
  });

  testWidgets('the reader hears when the schedule switches', (tester) async {
    var now = DateTime(2026, 12, 21, 20, 59, 59, 600);
    session.clock = () => now;
    session.reading = const ReadingSettings().withSchedule(
      const ThemeSchedule(
        day: (pageTheme: PageTheme.paper, warmth: 0),
        night: (pageTheme: PageTheme.night, warmth: 0.3),
      ),
    );
    var heard = 0;
    session.addListener(() => heard++);
    expect(session.readingNow.pageTheme, PageTheme.paper);
    now = DateTime(2026, 12, 21, 21, 0, 0, 200);
    await tester.pump(const Duration(seconds: 1));
    expect(heard, 1);
    expect(session.readingNow.pageTheme, PageTheme.night);
    expect(session.readingNow.warmth, 0.3);
    // Nothing more until the next switch: a check a minute later stays quiet.
    now = now.add(const Duration(minutes: 1));
    await tester.pump(const Duration(minutes: 1));
    expect(heard, 1);
    // Off: the watch stops at its next check.
    session.reading = const ReadingSettings();
    await tester.pump(const Duration(minutes: 1));
  });
}
