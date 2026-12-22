import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monterrey/theme/paper_theme.dart';
import 'package:monterrey/ui/book_cover.dart';

void main() {
  test('handoff tokens are carried through exactly', () {
    expect(PaperColors.paper.bg, const Color(0xFFF5EEE1));
    expect(PaperColors.paper.accent, const Color(0xFFB4532A));
    expect(PaperColors.paperNight.bg, const Color(0xFF110C09));
    expect(PaperColors.paperNight.accent, const Color(0xFFE0A04A));
    // rgba(224,160,74,.24) -> alpha 0x3D
    expect(PaperColors.paperNight.highlight, const Color(0x3DE0A04A));
  });

  test('type scale matches the README', () {
    expect(PaperText.screenTitle.fontSize, 40);
    expect(PaperText.screenTitle.letterSpacing, closeTo(-0.4, 1e-9));
    expect(PaperText.readingBody.height, 1.65);
    expect(PaperText.eyebrow.letterSpacing, closeTo(11 * 0.12, 1e-9));
    expect(PaperText.subtitle.fontStyle, FontStyle.italic);
  });

  test('ThemeData exposes the Paper extension for both themes', () {
    final day = buildPaperTheme(PaperTheme.day);
    final night = buildPaperTheme(PaperTheme.night);
    expect(day.extension<PaperTheme>()!.isNight, isFalse);
    expect(night.extension<PaperTheme>()!.isNight, isTrue);
    expect(day.scaffoldBackgroundColor, PaperColors.paper.bg);
    expect(night.colorScheme.primary, PaperColors.paperNight.accent);
  });

  test('pressed state darkens by day and lightens at night', () {
    final accentDay = PaperColors.paper.accent;
    expect(
      PaperTheme.day.pressed(accentDay).computeLuminance(),
      lessThan(accentDay.computeLuminance()),
    );
    final accentNight = PaperColors.paperNight.accent;
    expect(
      PaperTheme.night.pressed(accentNight).computeLuminance(),
      greaterThan(accentNight.computeLuminance()),
    );
  });

  test('placeholder cover colours are stable per title', () {
    expect(
      BookCover.placeholderColors('Middlemarch'),
      BookCover.placeholderColors('middlemarch'),
    );
    expect(coverPalette, contains(BookCover.placeholderColors('Moby-Dick')));
  });

  test('placeholder hash matches the web client (web/src/components/placeholderColors.test.ts)', () {
    for (final (title, index) in const [
      ('Middlemarch', 6),
      ('Moby-Dick', 5),
      ('My Ántonia', 8),
      ('Bleak House', 0),
    ]) {
      expect(
        BookCover.placeholderColors(title),
        coverPalette[index],
        reason: title,
      );
    }
  });

  test('soft hyphenation splits at syllable-like boundaries', () {
    String show(String s) => softHyphenate(s).replaceAll('­', '·');
    expect(show('Middlemarch'), 'Middle·march');
    expect(show('Walden'), 'Walden'); // short words untouched
    expect(show('The Age of Innocence'), 'The Age of Inno·cence');
  });

  test('reader page themes cover the 1b swatches', () {
    expect(ReaderPageTheme.values.map((t) => t.label), [
      'Paper',
      'Sepia',
      'Dusk',
      'Night',
    ]);
    expect(ReaderPageTheme.dusk.isDark, isTrue);
  });
}
