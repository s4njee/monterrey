import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monterrey/data/reading_settings.dart';
import 'package:monterrey/pages/reading_settings_sheet.dart';
import 'package:monterrey/theme/paper_theme.dart';

void main() {
  Future<List<ReadingFont>> pump(
    WidgetTester tester, {
    required bool ownFont,
  }) async {
    final chosen = <ReadingFont>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: buildPaperTheme(PaperTheme.day),
        home: Scaffold(
          body: SingleChildScrollView(
            child: ReadingFontList(
              font: ReadingFont.literata,
              ownFont: ownFont,
              onChanged: chosen.add,
            ),
          ),
        ),
      ),
    );
    return chosen;
  }

  testWidgets('System is offered, and Book’s own when the book names a font', (
    tester,
  ) async {
    final chosen = await pump(tester, ownFont: true);
    await tester.tap(find.text('System'));
    await tester.tap(find.text('Book’s own'));
    expect(chosen, [ReadingFont.system, ReadingFont.publisher]);
    expect(find.text(noBookFont), findsNothing);
  });

  testWidgets('Book’s own is greyed out, with the reason, when the book '
      'names no font', (tester) async {
    final chosen = await pump(tester, ownFont: false);
    expect(find.byKey(const ValueKey('font-publisher-off')), findsOneWidget);
    expect(find.text(noBookFont), findsOneWidget);
    await tester.tap(find.text('Book’s own'));
    expect(chosen, isEmpty);
    expect(
      tester.getSemantics(find.byKey(const ValueKey('font-publisher-off'))),
      matchesSemantics(
        label: 'Font, Book’s own. $noBookFont',
        isInMutuallyExclusiveGroup: true,
        hasCheckedState: true,
        hasEnabledState: true,
      ),
    );
  });

  test('Book’s own reads in Literata when the book names no font', () {
    expect(fontFor(ReadingFont.publisher, false), ReadingFont.literata);
    expect(fontFor(ReadingFont.publisher, true), ReadingFont.publisher);
    expect(fontFor(ReadingFont.publisher, null), ReadingFont.publisher);
    expect(fontFor(ReadingFont.system, false), ReadingFont.system);
  });

  test('System is the device’s font, kept as a choice', () {
    expect(ReadingFont.system.family, 'sans-serif'); // Roboto on Android
    expect(ReadingFont.system.label, 'System');
    expect(
      ReadingSettings.fromJson({'font': 'system'}).font,
      ReadingFont.system,
    );
  });
}
