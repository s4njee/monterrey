import 'package:flutter_test/flutter_test.dart';
import 'package:monterrey/data/reading_settings.dart';
import 'package:monterrey/theme/accent.dart';
import 'package:monterrey/theme/paper_theme.dart';

void main() {
  test('stores only the values the reader chose (v2)', () {
    expect(const ReadingSettings().toJson(), isEmpty);
    expect(const ReadingSettings().isDefault, isTrue);
    const s = ReadingSettings(
      pageTheme: PageTheme.sepia,
      warmth: 0.4,
      textSize: 8,
      font: ReadingFont.atkinson,
      layout: ReadingLayout.scroll,
      lineHeight: 1.9,
      margins: MarginChoice.wide,
      justify: false,
      hyphens: false,
      publisherStyles: true,
    );
    final json = s.toJson();
    expect(json['font'], 'atkinson');
    expect(json['margins'], 'wide');
    expect(ReadingSettings.fromJson(json, version: 2), s);
    // Choosing one value leaves the rest following the defaults.
    expect(
      const ReadingSettings().copyWith(font: ReadingFont.newsreader).toJson(),
      {'font': 'newsreader'},
    );
  });

  test('ignores unknown or out-of-range values', () {
    final s = ReadingSettings.fromJson({
      'pageTheme': 'neon',
      'font': 'comic-sans',
      'textSize': 42,
      'warmth': -1,
      'lineHeight': 9,
      'margins': 2,
      'justify': 'yes',
    }, version: 2);
    expect(s.toJson(), isEmpty);
    expect(s.pageTheme, PageTheme.auto);
    expect(s.margins, MarginChoice.narrow);
  });

  test('converts the M5 format like the server does', () {
    // Values equal to the old defaults were never chosen; steps map across.
    final v1 = ReadingSettings.fromJson({
      'pageTheme': 'auto',
      'warmth': 0,
      'textSize': 5,
      'font': 'literata',
      'layout': 'paged',
      'lineHeight': 1.65,
      'margins': 0,
      'justify': true,
      'hyphens': false,
      'publisherStyles': false,
    });
    expect(v1.toJson(), {'textSize': 6, 'margins': 'narrow', 'hyphens': false});
    final stored = ReadingSettings.fromJson({
      'pageTheme': 'dusk',
      'textSize': 3,
      'font': 'newsreader',
      'margins': 3,
    });
    expect(stored.toJson(), {
      'pageTheme': 'dusk',
      'font': 'newsreader',
      'margins': 'wide',
    });
    // Local storage marks the new format with "v".
    expect(ReadingSettings.fromJson({'v': 2, 'textSize': 2}).chosenTextSize, 2);
  });

  test('text size follows the system until chosen', () {
    const s = ReadingSettings();
    expect(s.textSize(1.0), 4); // 19 px, the design size
    expect(s.fontScale(1.0), 19 / 16);
    expect(s.textSize(0.85), 2); // 16.2 px → 15.5
    expect(s.textSize(1.3), 6); // 24.7 px → 23.5
    expect(s.textSize(2.0), 10); // 38 px → the largest, 36
    expect(s.copyWith(textSize: 1).textSize(2.0), 1);
  });

  test('defaults match the design: Literata, narrow margins', () {
    const s = ReadingSettings();
    expect(s.font.family, 'Literata');
    expect(s.margins.chars, 80);
    expect(MarginChoice.values.map((m) => m.chars), [120, 95, 80, 66, 55]);
    expect(MarginChoice.minimal.gutter, lessThan(MarginChoice.slim.gutter));
    expect(ReadingFont.publisher.family, isNull);
  });

  test('page palettes follow the 1b swatches and the app theme for Auto', () {
    expect(
      const ReadingSettings().palette(night: false).bg,
      PaperColors.paper.bg,
    );
    expect(
      const ReadingSettings().palette(night: true).bg,
      PaperColors.paperNight.bg,
    );
    final sepia = const ReadingSettings(pageTheme: PageTheme.sepia)
        .palette(night: true);
    expect(sepia.bg, ReaderPageTheme.sepia.bg);
    expect(sepia.accent, AppAccent.fallback.day); // light-page accents
    final dusk = const ReadingSettings(pageTheme: PageTheme.dusk);
    expect(dusk.palette(night: false).ink, ReaderPageTheme.dusk.ink);
    expect(dusk.isDark(night: false), isTrue);
  });

  test('warmth: no tint when off, amber and Kelvin scale when on', () {
    expect(const ReadingSettings().warmthTint, isNull);
    expect(const ReadingSettings().kelvin, 6500);
    const warm = ReadingSettings(warmth: 1);
    expect(warm.kelvin, 2200);
    expect(warm.warmthTint!.a, closeTo(0.24, 0.01));
  });
}
