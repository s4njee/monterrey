import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../theme/accent.dart';
import '../theme/paper_theme.dart';
import 'page_schedule.dart';
import 'reading_defaults.g.dart';
import 'server_fonts.dart';

/// Page palettes in the settings sheet. `auto` follows the app theme
/// (Paper by day, Night by night); `custom` is the reader's own colours (B3.8).
enum PageTheme {
  auto('Auto'),
  paper('Paper'),
  sepia('Sepia'),
  dusk('Dusk'),
  night('Night'),
  custom('Custom');

  const PageTheme(this.label);
  final String label;
}

/// Reading fonts: four bundled OFL families, the device's own, or the book's.
enum ReadingFont {
  literata('literata', 'Literata'),
  newsreader('newsreader', 'Newsreader'),
  sourceSerif('sourceSerif', 'Source Serif 4'),
  atkinson('atkinson', 'Atkinson Hyperlegible Next'),
  system('system', null),
  publisher('publisher', null);

  const ReadingFont(this.id, this._family);
  final String id;
  final String? _family;

  /// Font family name for Readium and Flutter; null uses the book's fonts.
  /// System is San Francisco on Apple devices and Roboto on Android: the
  /// names their web views give the system font. (Readium quotes the name.)
  String? get family => switch (this) {
    system =>
      Platform.isIOS || Platform.isMacOS ? '-apple-system' : 'sans-serif',
    _ => _family,
  };

  String get label => switch (this) {
    atkinson => 'Atkinson Hyperlegible',
    system => 'System',
    publisher => 'Book’s own',
    _ => family!,
  };
}

/// The font a book is read in: Book's own falls back to Literata when the
/// book names no font (B3.1). Null means not known yet.
ReadingFont fontFor(ReadingFont font, bool? bookNamesFont) =>
    font == ReadingFont.publisher && bookNamesFont == false
    ? ReadingFont.literata
    : font;

/// Why Book's own is greyed out (B3.1).
const noBookFont = 'This book doesn’t name a font, so it reads in Literata.';

enum ReadingLayout { paged, scroll }

/// How a page turns on a tap (backlog-tablet TAB-4). Kept on each device, not
/// synced: a slow tablet may want *None* while a phone keeps the slide. The fade
/// (B3.12) moves nothing.
enum PageTurn {
  slide('Slide'),
  fade('Soft fade'),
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
    this._darkPdf,
    this._paragraphSpacing,
    this._letterSpacing,
    this._wordSpacing,
    this._pageColors,
    this.themeSchedule,
    this.serverFont,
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
  final bool? _darkPdf;
  final double? _paragraphSpacing;
  final double? _letterSpacing;
  final double? _wordSpacing;
  final PageColors? _pageColors;

  /// When set, the page theme and warmth change by time of day (B3.8).
  final ThemeSchedule? themeSchedule;

  /// The id of a font an admin uploaded, when the reader chose one (B3.9):
  /// stored as `font: server:<id>`. It reads in [font] until it's kept here.
  final String? serverFont;

  /// The family the book is set in: a kept server font the book can load,
  /// else [font]'s.
  String? get family =>
      ServerFonts.instance.servable
          .where((f) => f.id == serverFont)
          .firstOrNull
          ?.cssFamily ??
      font.family;

  /// These settings with an uploaded font chosen (B3.9).
  ReadingSettings withServerFont(String id) => ReadingSettings.fromJson({
    ...toJson(),
    'font': 'server:$id',
  }, version: ReadingDefaults.version);

  /// The reader's own page and text colours, for [PageTheme.custom].
  PageColors get pageColors => _pageColors ?? PageColors.fallback;

  /// The settings in effect at [now]: a schedule sets the page theme and
  /// warmth for the time of day (B3.8).
  ReadingSettings inEffect(DateTime now) {
    final look = themeSchedule?.lookAt(now);
    return look == null
        ? this
        : copyWith(pageTheme: look.pageTheme, warmth: look.warmth);
  }

  /// These settings with [schedule] on, or off when null.
  ReadingSettings withSchedule(ThemeSchedule? schedule) => ReadingSettings(
    pageTheme: _pageTheme,
    warmth: _warmth,
    textSize: chosenTextSize,
    font: _font,
    layout: _layout,
    lineHeight: _lineHeight,
    margins: _margins,
    justify: _justify,
    hyphens: _hyphens,
    publisherStyles: _publisherStyles,
    darkPdf: _darkPdf,
    paragraphSpacing: _paragraphSpacing,
    letterSpacing: _letterSpacing,
    wordSpacing: _wordSpacing,
    pageColors: _pageColors,
    themeSchedule: schedule,
    serverFont: serverFont,
  );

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

  /// Whether a dark page theme also darkens PDF pages (B6.3).
  bool get darkPdf => _darkPdf ?? ReadingDefaults.darkPdf;

  /// Spacing in em (B3.2), as on the desktop. 0 leaves the book's own.
  double get paragraphSpacing =>
      _paragraphSpacing ?? ReadingDefaults.paragraphSpacing;
  double get letterSpacing => _letterSpacing ?? ReadingDefaults.letterSpacing;
  double get wordSpacing => _wordSpacing ?? ReadingDefaults.wordSpacing;

  /// Whether every setting follows the defaults (nothing to reset).
  bool get isDefault => toJson().isEmpty;

  /// How many settings the reader chose: what Reset would change.
  int get chosenCount => toJson().length;

  /// Reset asks first when it would change more than this many (B3.2).
  static const resetAsksAbove = 3;

  /// These settings with a preset's values chosen (B3.2).
  ReadingSettings withPreset(Map<String, Object> values) =>
      ReadingSettings.fromJson({
        ...toJson(),
        ...values,
      }, version: ReadingDefaults.version);

  /// These settings with a book's own over them (B3.6).
  ReadingSettings withOwn(ReadingSettings? own) =>
      own == null ? this : withPreset(own.toJson());

  /// The book's own settings after [before] was changed to [after] on its
  /// page: what changed is the book's, and what was taken away follows the
  /// reader's again. The schedule is never a book's.
  ReadingSettings changedBy(ReadingSettings before, ReadingSettings after) {
    final was = before.toJson(), now = after.toJson(), own = toJson();
    for (final key in {...was.keys, ...now.keys}) {
      if (jsonEncode(was[key]) == jsonEncode(now[key])) continue;
      if (now[key] case final Object value) {
        own[key] = value;
      } else {
        own.remove(key);
      }
    }
    own.remove('themeSchedule');
    return ReadingSettings.fromJson(own, version: ReadingDefaults.version);
  }

  /// These settings with no text size of the reader's own: it follows the
  /// system's.
  ReadingSettings withUsualTextSize() => ReadingSettings.fromJson({
    ...toJson()..remove('textSize'),
  }, version: ReadingDefaults.version);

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
    bool? darkPdf,
    double? paragraphSpacing,
    double? letterSpacing,
    double? wordSpacing,
    PageColors? pageColors,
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
    darkPdf: darkPdf ?? _darkPdf,
    paragraphSpacing: paragraphSpacing ?? _paragraphSpacing,
    letterSpacing: letterSpacing ?? _letterSpacing,
    wordSpacing: wordSpacing ?? _wordSpacing,
    pageColors: pageColors ?? _pageColors,
    themeSchedule: themeSchedule,
    // Choosing a bundled font sets the uploaded one aside.
    serverFont: font != null ? null : serverFont,
  );

  /// The chosen values, as the server stores them (format v2).
  Map<String, Object> toJson() => {
    'pageTheme': ?_pageTheme?.name,
    'warmth': ?_warmth,
    'textSize': ?chosenTextSize,
    'font': ?(serverFont == null ? _font?.id : 'server:$serverFont'),
    'layout': ?_layout?.name,
    'lineHeight': ?_lineHeight,
    'margins': ?_margins?.name,
    'justify': ?_justify,
    'hyphens': ?_hyphens,
    'publisherStyles': ?_publisherStyles,
    'darkPdf': ?_darkPdf,
    'paragraphSpacing': ?_paragraphSpacing,
    'letterSpacing': ?_letterSpacing,
    'wordSpacing': ?_wordSpacing,
    'pageColors': ?_pageColors?.toJson(),
    'themeSchedule': ?themeSchedule?.toJson(),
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
      darkPdf: flag(json['darkPdf']),
      paragraphSpacing: number(
        json['paragraphSpacing'],
        ReadingDefaults.paragraphSpacingMin,
        ReadingDefaults.paragraphSpacingMax,
      ),
      letterSpacing: number(
        json['letterSpacing'],
        ReadingDefaults.letterSpacingMin,
        ReadingDefaults.letterSpacingMax,
      ),
      wordSpacing: number(
        json['wordSpacing'],
        ReadingDefaults.wordSpacingMin,
        ReadingDefaults.wordSpacingMax,
      ),
      pageColors: PageColors.fromJson(json['pageColors']),
      serverFont: serverFontId(json['font']),
      themeSchedule: ThemeSchedule.fromJson(json['themeSchedule']),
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
  /// [chrome]: for the controls, whose text stays legible on custom colours
  /// that are hard to read, so they can be put right (B3.8).
  PaperColors palette({
    required bool night,
    bool highContrast = false,
    AppAccent accent = AppAccent.fallback,
    bool chrome = false,
  }) {
    if (_blackOnWhite) return PaperTheme.eInk.colors;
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
    return _palette(night, day, dark, chrome);
  }

  PaperColors _palette(
    bool night,
    PaperColors day,
    PaperColors dark, [
    bool chrome = false,
  ]) => switch (pageTheme) {
    PageTheme.auto => night ? dark : day,
    PageTheme.paper => day,
    PageTheme.night => dark,
    PageTheme.custom => _custom(
      chrome && pageColors.low
          ? pageColors.copyWith(
              ink: luminanceOf(pageColors.bg) > 0.179
                  ? const Color(0xFF000000)
                  : const Color(0xFFFFFFFF),
            )
          : pageColors,
      day,
      dark,
    ),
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
      line: Color.lerp(ReaderPageTheme.dusk.bg, ReaderPageTheme.dusk.ink, 0.16),
      textFaint: Color.lerp(
        ReaderPageTheme.dusk.bg,
        ReaderPageTheme.dusk.ink,
        0.5,
      ),
    ),
  };

  /// The reader's own colours over the Paper or Paper Night palette,
  /// whichever is nearer, with its lines and surfaces mixed from them.
  static PaperColors _custom(
    PageColors own,
    PaperColors day,
    PaperColors dark,
  ) {
    final base = own.isDark ? dark : day;
    Color? mix(double t) => Color.lerp(own.bg, own.ink, t);
    return base.copyWith(
      bg: own.bg,
      ink: own.ink,
      surface: mix(0.06),
      sheet: mix(0.06),
      line: mix(0.15),
      textSecondary: mix(0.7),
      textFaint: mix(0.5),
    );
  }

  /// Whether the reading page is dark (drives the reader's chrome brightness).
  bool isDark({required bool night}) => switch (pageTheme) {
    PageTheme.auto => night,
    PageTheme.night || PageTheme.dusk => true,
    PageTheme.custom => pageColors.isDark,
    _ => false,
  };

  /// Pure black on white needs no tints: its chrome is black on white too.
  bool get _blackOnWhite =>
      pageTheme == PageTheme.custom && pageColors == PageColors.eInk;

  /// These settings on an e-ink screen (B12.7), whatever the page theme.
  ReadingSettings get onEInk => copyWith(
    pageTheme: PageTheme.custom,
    pageColors: PageColors.eInk,
    warmth: 0,
  );

  /// The reader's theme: Paper chrome recoloured to the page palette.
  ThemeData theme({
    required bool night,
    bool highContrast = false,
    AppAccent accent = AppAccent.fallback,
  }) {
    if (_blackOnWhite) return buildPaperTheme(PaperTheme.eInk);
    final dark = isDark(night: night);
    return buildPaperTheme(
      PaperTheme(
        colors: palette(
          night: night,
          highContrast: highContrast,
          accent: accent,
          chrome: true,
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
