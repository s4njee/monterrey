import 'package:material_ui/material_ui.dart';

import '../theme/accent.dart';
import '../theme/paper_theme.dart';
import 'reading_defaults.g.dart';

/// Page palettes in the settings sheet. `auto` follows the app theme
/// (Paper by day, Night by night).
enum PageTheme {
  auto('Auto'),
  paper('Paper'),
  sepia('Sepia'),
  dusk('Dusk'),
  night('Night');

  const PageTheme(this.label);
  final String label;
}

/// Reading fonts: four bundled OFL families, or the book's own.
enum ReadingFont {
  literata('literata', 'Literata'),
  newsreader('newsreader', 'Newsreader'),
  sourceSerif('sourceSerif', 'Source Serif 4'),
  atkinson('atkinson', 'Atkinson Hyperlegible Next'),
  publisher('publisher', null);

  const ReadingFont(this.id, this.family);
  final String id;

  /// Font family name for Readium and Flutter; null uses the book's fonts.
  final String? family;

  String get label => switch (this) {
    atkinson => 'Atkinson Hyperlegible',
    publisher => 'Book’s own',
    _ => family!,
  };
}

enum ReadingLayout { paged, scroll }

/// How a page turns on a tap (backlog-tablet TAB-4). Kept on each device, not
/// synced: a slow tablet may want *None* while a phone keeps the slide.
enum PageTurn {
  slide('Slide'),
  none('None');

  const PageTurn(this.label);
  final String label;
}

/// Margins as a target line length (backlog R2.3): the text column is sized so a
/// line holds about this many characters, within the screen.
enum MarginChoice {
  minimal('Minimal'),
  slim('Slim'),
  narrow('Narrow'),
  normal('Normal'),
  wide('Wide');

  const MarginChoice(this.label);
  final String label;

  /// Target characters per line.
  int get chars => ReadingDefaults.marginChars[name]!;

  /// The space beside the text, as a factor of the reader's standard gutter:
  /// below 1, text runs closer to the screen's edges.
  double get gutter => ReadingDefaults.marginGutters[name]!;
}

/// Reading settings shared by the user's devices (`/api/me/settings`).
///
/// Only the values a reader chose are stored (format v2, backlog R2.7). Anything
/// left null follows [ReadingDefaults], so a change to a default reaches every
/// reader who never changed that setting. The text size follows the system text
/// size until the reader picks one (R2.1).
@immutable
class ReadingSettings {
  const ReadingSettings({
    this._pageTheme,
    this._warmth,
    int? textSize,
    this._font,
    this._layout,
    this._lineHeight,
    this._margins,
    this._justify,
    this._hyphens,
    this._publisherStyles,
  }) : chosenTextSize = textSize;

  final PageTheme? _pageTheme;
  final double? _warmth;

  /// The text size step the reader picked, or null to follow the system size.
  final int? chosenTextSize;
  final ReadingFont? _font;
  final ReadingLayout? _layout;
  final double? _lineHeight;
  final MarginChoice? _margins;
  final bool? _justify;
  final bool? _hyphens;
  final bool? _publisherStyles;

  PageTheme get pageTheme =>
      _pageTheme ?? PageTheme.values.byName(ReadingDefaults.pageTheme);

  /// The page theme in use: Auto follows the app, as Paper or Night.
  PageTheme shownTheme({required bool night}) => switch (pageTheme) {
    PageTheme.auto => night ? PageTheme.night : PageTheme.paper,
    final theme => theme,
  };

  /// 0 (off) … 1 (warmest, ≈2200 K).
  double get warmth => _warmth ?? ReadingDefaults.warmth;
  ReadingFont get font =>
      _font ??
      ReadingFont.values.firstWhere((f) => f.id == ReadingDefaults.font);
  ReadingLayout get layout =>
      _layout ?? ReadingLayout.values.byName(ReadingDefaults.layout);
  double get lineHeight => _lineHeight ?? ReadingDefaults.lineHeight;
  MarginChoice get margins =>
      _margins ?? MarginChoice.values.byName(ReadingDefaults.margins);
  bool get justify => _justify ?? ReadingDefaults.justify;
  bool get hyphens => _hyphens ?? ReadingDefaults.hyphens;
  bool get publisherStyles =>
      _publisherStyles ?? ReadingDefaults.publisherStyles;

  /// Whether every setting follows the defaults (nothing to reset).
  bool get isDefault => toJson().isEmpty;

  static int get textSizes => ReadingDefaults.textSizePx.length;

  /// The step closest to the design size (19 px) scaled by the system text
  /// scale: Dynamic Type on iOS, the font scale on Android.
  static int systemTextSize(double systemScale) =>
      nearestTextSize(ReadingDefaults.designPx * systemScale);

  /// The step whose size is closest to [px].
  static int nearestTextSize(double px) {
    var best = 0;
    for (var i = 1; i < textSizes; i++) {
      if ((ReadingDefaults.textSizePx[i] - px).abs() <
          (ReadingDefaults.textSizePx[best] - px).abs()) {
        best = i;
      }
    }
    return best;
  }

  /// The text size step in effect.
  int textSize(double systemScale) =>
      (chosenTextSize ?? systemTextSize(systemScale)).clamp(0, textSizes - 1);

  /// Body text size in px for a step.
  static double textPx(int step) =>
      ReadingDefaults.textSizePx[step.clamp(0, textSizes - 1)];

  /// Readium font scale (1.0 = 16 px) for the size in effect.
  double fontScale(double systemScale) =>
      textPx(textSize(systemScale)) / ReadingDefaults.basePx;

  /// Warmth as a colour temperature, for the sheet's label (6500 K … 2200 K).
  int get kelvin => (6500 - warmth * (6500 - 2200)).round();

  /// Sets the given values as chosen.
  ReadingSettings copyWith({
    PageTheme? pageTheme,
    double? warmth,
    int? textSize,
    ReadingFont? font,
    ReadingLayout? layout,
    double? lineHeight,
    MarginChoice? margins,
    bool? justify,
    bool? hyphens,
    bool? publisherStyles,
  }) => ReadingSettings(
    pageTheme: pageTheme ?? _pageTheme,
    warmth: warmth ?? _warmth,
    textSize: textSize ?? chosenTextSize,
    font: font ?? _font,
    layout: layout ?? _layout,
    lineHeight: lineHeight ?? _lineHeight,
    margins: margins ?? _margins,
    justify: justify ?? _justify,
    hyphens: hyphens ?? _hyphens,
    publisherStyles: publisherStyles ?? _publisherStyles,
  );

  /// The chosen values, as the server stores them (format v2).
  Map<String, Object> toJson() => {
    'pageTheme': ?_pageTheme?.name,
    'warmth': ?_warmth,
    'textSize': ?chosenTextSize,
    'font': ?_font?.id,
    'layout': ?_layout?.name,
    'lineHeight': ?_lineHeight,
    'margins': ?_margins?.name,
    'justify': ?_justify,
    'hyphens': ?_hyphens,
    'publisherStyles': ?_publisherStyles,
  };

  /// Parses settings from the server or local storage. [version] is the
  /// format: 2 holds only chosen values; anything else is the M5 format, where
  /// every value was stored (see [fromV1]). Invalid values are ignored.
  factory ReadingSettings.fromJson(Map<String, Object?> json, {int? version}) {
    if ((version ?? json['v']) != ReadingDefaults.version) {
      return ReadingSettings.fromV1(json);
    }
    T? pick<T extends Enum>(
      List<T> values,
      Object? raw, [
      String Function(T)? key,
    ]) {
      for (final v in values) {
        if ((key?.call(v) ?? v.name) == raw) return v;
      }
      return null;
    }

    double? number(Object? raw, double lo, double hi) =>
        raw is num && raw >= lo && raw <= hi ? raw.toDouble() : null;
    bool? flag(Object? raw) => raw is bool ? raw : null;
    final size = json['textSize'];
    return ReadingSettings(
      pageTheme: pick(PageTheme.values, json['pageTheme']),
      warmth: number(
        json['warmth'],
        ReadingDefaults.warmthMin,
        ReadingDefaults.warmthMax,
      ),
      textSize: size is int && size >= 0 && size < textSizes ? size : null,
      font: pick(ReadingFont.values, json['font'], (f) => f.id),
      layout: pick(ReadingLayout.values, json['layout']),
      lineHeight: number(
        json['lineHeight'],
        ReadingDefaults.lineHeightMin,
        ReadingDefaults.lineHeightMax,
      ),
      margins: pick(MarginChoice.values, json['margins']),
      justify: flag(json['justify']),
      hyphens: flag(json['hyphens']),
      publisherStyles: flag(json['publisherStyles']),
    );
  }

  /// Converts the M5 format, where every value was stored: a value equal to the
  /// old default counts as never chosen, and the 7 text-size and 4 margin steps
  /// map to the nearest new ones. Mirrors the server's `fromV1`.
  factory ReadingSettings.fromV1(Map<String, Object?> json) {
    bool chosen(String key) {
      final value = json[key];
      final old = ReadingDefaults.v1Defaults[key];
      if (value == null) return false;
      if (value is num && old is num) return value != old;
      return value != old;
    }

    final v2 = <String, Object?>{
      for (final key in [
        'pageTheme',
        'warmth',
        'font',
        'layout',
        'lineHeight',
        'justify',
        'hyphens',
        'publisherStyles',
      ])
        if (chosen(key)) key: json[key],
    };
    final size = json['textSize'];
    if (chosen('textSize') && size is num) {
      final step = size.toInt();
      if (step >= 0 && step < ReadingDefaults.v1TextScales.length) {
        v2['textSize'] = nearestTextSize(
          ReadingDefaults.v1TextScales[step] * ReadingDefaults.basePx,
        );
      }
    }
    final margins = json['margins'];
    if (chosen('margins') && margins is num) {
      final step = margins.toInt();
      if (step >= 0 && step < ReadingDefaults.v1Margins.length) {
        v2['margins'] = ReadingDefaults.v1Margins[step];
      }
    }
    return ReadingSettings.fromJson(v2, version: ReadingDefaults.version);
  }

  /// The colours of the reading page and its chrome. Sepia and Dusk keep the
  /// app palette's accents but take the page and ink from the 1b swatches.
  PaperColors palette({
    required bool night,
    bool highContrast = false,
    AppAccent accent = AppAccent.fallback,
  }) {
    final day = accent.apply(
      highContrast ? PaperColors.paperHighContrast : PaperColors.paper,
      night: false,
      highContrast: highContrast,
    );
    final dark = accent.apply(
      highContrast
          ? PaperColors.paperNightHighContrast
          : PaperColors.paperNight,
      night: true,
      highContrast: highContrast,
    );
    return _palette(night, day, dark);
  }

  PaperColors _palette(bool night, PaperColors day, PaperColors dark) =>
      switch (pageTheme) {
        PageTheme.auto => night ? dark : day,
        PageTheme.paper => day,
        PageTheme.night => dark,
        PageTheme.sepia => day.copyWith(
          bg: ReaderPageTheme.sepia.bg,
          ink: ReaderPageTheme.sepia.ink,
          surface: Color.lerp(
            ReaderPageTheme.sepia.bg,
            ReaderPageTheme.sepia.ink,
            0.06,
          ),
          sheet: Color.lerp(
            ReaderPageTheme.sepia.bg,
            ReaderPageTheme.sepia.ink,
            0.06,
          ),
          line: Color.lerp(
            ReaderPageTheme.sepia.bg,
            ReaderPageTheme.sepia.ink,
            0.14,
          ),
        ),
        PageTheme.dusk => dark.copyWith(
          bg: ReaderPageTheme.dusk.bg,
          ink: ReaderPageTheme.dusk.ink,
          surface: Color.lerp(
            ReaderPageTheme.dusk.bg,
            ReaderPageTheme.dusk.ink,
            0.07,
          ),
          sheet: Color.lerp(
            ReaderPageTheme.dusk.bg,
            ReaderPageTheme.dusk.ink,
            0.07,
          ),
          line: Color.lerp(
            ReaderPageTheme.dusk.bg,
            ReaderPageTheme.dusk.ink,
            0.16,
          ),
          textFaint: Color.lerp(
            ReaderPageTheme.dusk.bg,
            ReaderPageTheme.dusk.ink,
            0.5,
          ),
        ),
      };

  /// Whether the reading page is dark (drives the reader's chrome brightness).
  bool isDark({required bool night}) => switch (pageTheme) {
    PageTheme.auto => night,
    PageTheme.night || PageTheme.dusk => true,
    _ => false,
  };

  /// The reader's theme: Paper chrome recoloured to the page palette.
  ThemeData theme({
    required bool night,
    bool highContrast = false,
    AppAccent accent = AppAccent.fallback,
  }) {
    final dark = isDark(night: night);
    return buildPaperTheme(
      PaperTheme(
        colors: palette(
          night: night,
          highContrast: highContrast,
          accent: accent,
        ),
        shadows: dark ? PaperShadows.paperNight : PaperShadows.paper,
        isNight: dark,
      ),
    );
  }

  /// Colour laid over the page for warmth: amber, stronger as warmth rises.
  Color? get warmthTint => warmth <= 0
      ? null
      : const Color(0xFFE08A3A).withValues(alpha: 0.24 * warmth);

  @override
  bool operator ==(Object other) =>
      other is ReadingSettings && _key == other._key;

  @override
  int get hashCode => _key.hashCode;

  String get _key => toJson().toString();
}
