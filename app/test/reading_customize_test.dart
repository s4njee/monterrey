import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monterrey/data/reading_defaults.g.dart';
import 'package:monterrey/data/reading_settings.dart';
import 'package:monterrey/pages/reading_settings_sheet.dart';
import 'package:monterrey/reader/epub_engine.dart';
import 'package:monterrey/theme/paper_theme.dart';

void main() {
  Widget app(Widget child) => MaterialApp(
    theme: buildPaperTheme(PaperTheme.day),
    home: Scaffold(body: SingleChildScrollView(child: child)),
  );

  group('spacing and presets (B3.2)', () {
    test('spacing is kept within its range, as the server does', () {
      final s = ReadingSettings.fromJson({
        'paragraphSpacing': 1,
        'letterSpacing': 0.04,
        'wordSpacing': 0.12,
      }, version: 2);
      expect(s.toJson(), {
        'paragraphSpacing': 1.0,
        'letterSpacing': 0.04,
        'wordSpacing': 0.12,
      });
      final bad = ReadingSettings.fromJson({
        'paragraphSpacing': 3,
        'letterSpacing': -0.1,
        'wordSpacing': 0.5,
      }, version: 2);
      expect(bad.isDefault, isTrue);
      expect(bad.letterSpacing, 0);
    });

    test(
      'Easier to read sets Atkinson, wider spacing and no justification',
      () {
        final easier = ReadingDefaults.presets.firstWhere(
          (p) => p.id == 'easier',
        );
        expect(easier.name, 'Easier to read');
        final s = const ReadingSettings(warmth: 0.3).withPreset(easier.values);
        expect(s.font, ReadingFont.atkinson);
        expect(s.justify, isFalse);
        expect(s.letterSpacing, greaterThan(0));
        expect(s.wordSpacing, greaterThan(0));
        expect(s.warmth, 0.3, reason: 'a preset keeps what it doesn’t set');
        for (final p in ReadingDefaults.presets) {
          expect(
            const ReadingSettings().withPreset(p.values).chosenCount,
            p.values.length,
            reason: '${p.id}: every value is a valid setting',
          );
        }
      },
    );

    test('Readium gets the spacing as the web does, and real bold', () {
      const s = ReadingSettings(
        paragraphSpacing: 1,
        letterSpacing: 0.04,
        wordSpacing: 0,
      );
      final plain = EpubEngine.paperPreferences(PaperColors.paper, s, 1, 1);
      expect(plain.paragraphSpacing, 1);
      // Readium halves letter spacing; the web uses it as given.
      expect(plain.letterSpacing, 0.08);
      expect(plain.wordSpacing, isNull, reason: '0 leaves the book’s own');
      expect(plain.fontWeight, isNull);
      final bold = EpubEngine.paperPreferences(
        PaperColors.paper,
        s,
        1,
        1,
        boldText: true,
      );
      expect(bold.fontWeight, 1.5); // 600
    });

    testWidgets('the spacing sliders choose a value', (tester) async {
      ReadingSettings? chosen;
      await tester.pumpWidget(
        app(
          ReadingCustomize(
            settings: const ReadingSettings(),
            onChanged: (s) => chosen = s,
          ),
        ),
      );
      await tester.tap(find.text('Customize'));
      await tester.pumpAndSettle();
      final slider = find.byKey(const ValueKey('spacing-Letter spacing'));
      await tester.ensureVisible(slider);
      await tester.tap(slider);
      expect(chosen?.letterSpacing, closeTo(0.08, 0.011));
      expect(find.text('Word spacing'), findsOneWidget);
      expect(find.text('Paragraph spacing'), findsOneWidget);
    });

    testWidgets('a preset is chosen with one tap', (tester) async {
      ReadingSettings? chosen;
      await tester.pumpWidget(
        app(
          ReadingPresetList(
            settings: const ReadingSettings(),
            onChanged: (s) => chosen = s,
          ),
        ),
      );
      expect(find.text('Easier to read'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('preset-easier')));
      expect(chosen?.font, ReadingFont.atkinson);
      expect(chosen?.justify, isFalse);
    });
  });

  group('reset (B3.2)', () {
    Future<bool?> ask(WidgetTester tester, int chosen, String? answer) async {
      bool? result;
      await tester.pumpWidget(
        app(
          Builder(
            builder: (context) => TextButton(
              onPressed: () async =>
                  result = await confirmReset(context, chosen),
              child: const Text('Reset to defaults'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Reset to defaults'));
      await tester.pumpAndSettle();
      if (answer != null) {
        expect(
          find.text('This resets $chosen reading settings to their defaults.'),
          findsOneWidget,
        );
        await tester.tap(
          answer == 'Reset'
              ? find.byKey(const ValueKey('confirm-reset'))
              : find.text(answer),
        );
        await tester.pumpAndSettle();
      }
      return result;
    }

    testWidgets('three choices or fewer reset at once', (tester) async {
      expect(await ask(tester, 3, null), isTrue);
      expect(find.byType(AlertDialog), findsNothing);
    });

    testWidgets('more than three asks first', (tester) async {
      expect(await ask(tester, 7, 'Keep my settings'), isFalse);
      expect(await ask(tester, 7, 'Reset'), isTrue);
    });
  });

  testWidgets('Bold Text: says whether it’s on, and can be switched off', (
    tester,
  ) async {
    bool? follow;
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(boldText: true),
        child: app(BoldTextSwitch(value: true, onChanged: (v) => follow = v)),
      ),
    );
    expect(
      find.textContaining('is on, so books use a bolder weight'),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('follow-bold-text')));
    expect(follow, isFalse);
  });
}
