import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monterrey/data/local_library.dart';
import 'package:monterrey/data/reading_settings.dart';
import 'package:monterrey/data/session.dart';
import 'package:monterrey/reader/e_ink_refresh.dart';
import 'package:monterrey/theme/paper_theme.dart';

/// B12.7: black on white, and a redraw every few turns.
void main() {
  test('the page is black on white, whatever was chosen', () async {
    final local = LocalLibrary(Directory.systemTemp, NativeDatabase.memory());
    addTearDown(local.close);
    final session = Session(local);
    addTearDown(session.dispose);
    await session.setReading(
      const ReadingSettings(pageTheme: PageTheme.sepia, warmth: 0.5),
    );
    await session.setEInk(true);
    for (final night in [false, true]) {
      final page = session.readingNow;
      expect(page.palette(night: night), PaperTheme.eInk.colors);
      expect(page.isDark(night: night), isFalse);
      expect(page.warmthTint, isNull);
    }
    // The choice is still there, for this device later and for the others.
    expect(session.reading.pageTheme, PageTheme.sepia);
    await session.setEInk(false);
    expect(session.readingNow.pageTheme, PageTheme.sepia);
  });

  testWidgets('redraws every few turns, not on each', (tester) async {
    final turns = ValueNotifier(0);
    addTearDown(turns.dispose);
    Future<void> show(int every) => tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: EInkRefresh(turns: turns, every: every),
      ),
    );
    Color? shown() => tester
        .widgetList<ColoredBox>(find.byType(ColoredBox))
        .map((box) => box.color)
        .firstOrNull;

    await show(3);
    for (var i = 0; i < 2; i++) {
      turns.value++;
      await tester.pump();
      expect(shown(), isNull);
    }
    turns.value++;
    await tester.pump();
    expect(shown(), Colors.black);
    await tester.pump(EInkRefresh.step);
    expect(shown(), Colors.white);
    await tester.pump(EInkRefresh.step);
    expect(shown(), isNull);
    turns.value++;
    await tester.pump();
    expect(shown(), isNull);

    await show(0);
    turns.value += 50;
    await tester.pump();
    expect(shown(), isNull);
  });
}
