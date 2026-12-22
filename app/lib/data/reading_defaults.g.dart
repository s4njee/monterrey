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
  static const darkPdf = true;
  static const paragraphSpacing = 0.0;
  static const letterSpacing = 0.0;
  static const wordSpacing = 0.0;

  static const pageThemeChoices = <String>['auto', 'paper', 'sepia', 'dusk', 'night', 'custom'];
  static const fontChoices = <String>['literata', 'newsreader', 'sourceSerif', 'atkinson', 'system', 'publisher'];
  static const layoutChoices = <String>['paged', 'scroll'];
  static const marginsChoices = <String>['minimal', 'slim', 'narrow', 'normal', 'wide'];

  static const warmthMin = 0.0;
  static const warmthMax = 1.0;
  static const lineHeightMin = 1.2;
  static const lineHeightMax = 2.2;
  static const paragraphSpacingMin = 0.0;
  static const paragraphSpacingMax = 2.0;
  static const letterSpacingMin = 0.0;
  static const letterSpacingMax = 0.15;
  static const wordSpacingMin = 0.0;
  static const wordSpacingMax = 0.3;

  /// Named presets: the values each one sets (backlog B3.2).
  static const presets = <({String id, String name, Map<String, Object> values})>[
    (id: 'easier', name: 'Easier to read', values: {'font': 'atkinson', 'lineHeight': 1.9, 'letterSpacing': 0.04, 'wordSpacing': 0.12, 'paragraphSpacing': 1.0, 'justify': false, 'hyphens': false}),
    (id: 'large-print', name: 'Large print', values: {'textSize': 9, 'font': 'atkinson', 'lineHeight': 1.8, 'margins': 'wide', 'justify': false}),
    (id: 'compact', name: 'Compact', values: {'textSize': 3, 'lineHeight': 1.35, 'margins': 'slim', 'paragraphSpacing': 0.5}),
    (id: 'low-light', name: 'Low light', values: {'pageTheme': 'night', 'warmth': 0.45}),
  ];

  /// Custom page colours to start from, and the contrast below which the
  /// editor warns (WCAG AA, backlog B3.8).
  static const customBg = '#F5EEE1';
  static const customInk = '#3B2A1E';
  static const minContrast = 4.5;

  /// A new schedule (B3.8).
  static const scheduleDayAt = '07:00';
  static const scheduleNightAt = '21:00';
  static const scheduleDay = (pageTheme: 'paper', warmth: 0.0);
  static const scheduleNight = (pageTheme: 'night', warmth: 0.3);

  /// Places to work out sunrise and sunset for.
  static const places = <({String name, double lat, double lon})>[
    (name: 'Accra', lat: 5.6, lon: -0.19),
    (name: 'Addis Ababa', lat: 9.03, lon: 38.74),
    (name: 'Amsterdam', lat: 52.37, lon: 4.9),
    (name: 'Anchorage', lat: 61.22, lon: -149.9),
    (name: 'Athens', lat: 37.98, lon: 23.73),
    (name: 'Auckland', lat: -36.85, lon: 174.76),
    (name: 'Bangkok', lat: 13.76, lon: 100.5),
    (name: 'Barcelona', lat: 41.39, lon: 2.17),
    (name: 'Beijing', lat: 39.9, lon: 116.41),
    (name: 'Berlin', lat: 52.52, lon: 13.4),
    (name: 'Bogotá', lat: 4.71, lon: -74.07),
    (name: 'Buenos Aires', lat: -34.6, lon: -58.38),
    (name: 'Cairo', lat: 30.04, lon: 31.24),
    (name: 'Cape Town', lat: -33.92, lon: 18.42),
    (name: 'Chicago', lat: 41.88, lon: -87.63),
    (name: 'Colombo', lat: 6.93, lon: 79.86),
    (name: 'Delhi', lat: 28.61, lon: 77.21),
    (name: 'Dubai', lat: 25.2, lon: 55.27),
    (name: 'Dublin', lat: 53.35, lon: -6.26),
    (name: 'Edinburgh', lat: 55.95, lon: -3.19),
    (name: 'Helsinki', lat: 60.17, lon: 24.94),
    (name: 'Hong Kong', lat: 22.32, lon: 114.17),
    (name: 'Honolulu', lat: 21.31, lon: -157.86),
    (name: 'Istanbul', lat: 41.01, lon: 28.98),
    (name: 'Jakarta', lat: -6.21, lon: 106.85),
    (name: 'Johannesburg', lat: -26.2, lon: 28.05),
    (name: 'Karachi', lat: 24.86, lon: 67.01),
    (name: 'Lagos', lat: 6.52, lon: 3.38),
    (name: 'Lima', lat: -12.05, lon: -77.04),
    (name: 'Lisbon', lat: 38.72, lon: -9.14),
    (name: 'London', lat: 51.51, lon: -0.13),
    (name: 'Los Angeles', lat: 34.05, lon: -118.24),
    (name: 'Madrid', lat: 40.42, lon: -3.7),
    (name: 'Manila', lat: 14.6, lon: 120.98),
    (name: 'Melbourne', lat: -37.81, lon: 144.96),
    (name: 'Mexico City', lat: 19.43, lon: -99.13),
    (name: 'Monterrey', lat: 25.69, lon: -100.32),
    (name: 'Montréal', lat: 45.5, lon: -73.57),
    (name: 'Moscow', lat: 55.76, lon: 37.62),
    (name: 'Mumbai', lat: 19.08, lon: 72.88),
    (name: 'Nairobi', lat: -1.29, lon: 36.82),
    (name: 'New York', lat: 40.71, lon: -74.01),
    (name: 'Oslo', lat: 59.91, lon: 10.75),
    (name: 'Paris', lat: 48.86, lon: 2.35),
    (name: 'Reykjavík', lat: 64.15, lon: -21.94),
    (name: 'Rome', lat: 41.9, lon: 12.5),
    (name: 'San Francisco', lat: 37.77, lon: -122.42),
    (name: 'Santiago', lat: -33.45, lon: -70.67),
    (name: 'São Paulo', lat: -23.55, lon: -46.63),
    (name: 'Seattle', lat: 47.61, lon: -122.33),
    (name: 'Seoul', lat: 37.57, lon: 126.98),
    (name: 'Singapore', lat: 1.35, lon: 103.82),
    (name: 'Stockholm', lat: 59.33, lon: 18.07),
    (name: 'Sydney', lat: -33.87, lon: 151.21),
    (name: 'Taipei', lat: 25.03, lon: 121.57),
    (name: 'Tokyo', lat: 35.68, lon: 139.69),
    (name: 'Toronto', lat: 43.65, lon: -79.38),
    (name: 'Tromsø', lat: 69.65, lon: 18.96),
    (name: 'Vancouver', lat: 49.28, lon: -123.12),
    (name: 'Vienna', lat: 48.21, lon: 16.37),
    (name: 'Warsaw', lat: 52.23, lon: 21.01),
  ];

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
