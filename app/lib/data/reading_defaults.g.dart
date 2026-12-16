// GENERATED from design/reading-settings.json by tools/gen_tokens.dart. Do not edit.
// dart format off

/// Reading settings defaults, choices and ranges shared with the web reader
/// and the server (design/reading-settings.json).
abstract final class ReadingDefaults {
  /// Settings format: v2 stores only the values a reader chose.
  static const version = 2;

  /// Body text size per step, in px at the OS default (16 px = 1.0).
  static const textSizePx = <double>[13.0, 14.0, 15.5, 17.0, 19.0, 21.0, 23.5, 26.0, 29.0, 32.5, 36.0];
  static const basePx = 16.0;
  static const designPx = 19.0;

  /// Target characters per line for each margin choice.
  static const marginChars = <String, int>{
    'minimal': 120,
    'slim': 95,
    'narrow': 80,
    'normal': 66,
    'wide': 55,
  };

  /// The space beside the text for each margin choice, as a factor of the
  /// reader's standard gutter.
  static const marginGutters = <String, double>{
    'minimal': 0.25,
    'slim': 0.5,
    'narrow': 1.0,
    'normal': 1.0,
    'wide': 1.0,
  };

  static const pageTheme = 'auto';
  static const warmth = 0.0;
  static const font = 'literata';
  static const layout = 'paged';
  static const lineHeight = 1.65;
  static const margins = 'narrow';
  static const justify = true;
  static const hyphens = true;
  static const publisherStyles = false;

  static const pageThemeChoices = <String>['auto', 'paper', 'sepia', 'dusk', 'night'];
  static const fontChoices = <String>['literata', 'newsreader', 'sourceSerif', 'atkinson', 'publisher'];
  static const layoutChoices = <String>['paged', 'scroll'];
  static const marginsChoices = <String>['minimal', 'slim', 'narrow', 'normal', 'wide'];

  static const warmthMin = 0.0;
  static const warmthMax = 1.0;
  static const lineHeightMin = 1.2;
  static const lineHeightMax = 2.2;

  /// The M5 (v1) format, for migrating stored settings.
  static const v1Defaults = <String, Object>{
    'pageTheme': 'auto',
    'warmth': 0,
    'textSize': 3,
    'font': 'literata',
    'layout': 'paged',
    'lineHeight': 1.65,
    'margins': 1,
    'justify': true,
    'hyphens': true,
    'publisherStyles': false,
  };
  static const v1TextScales = <double>[0.9, 1.0, 1.1, 1.1875, 1.32, 1.48, 1.68];
  static const v1Margins = <String>['narrow', 'normal', 'wide', 'wide'];
}
