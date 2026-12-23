import 'accent.dart';

import 'package:material_ui/material_ui.dart';

import 'tokens.g.dart';

export 'tokens.g.dart';

/// The Paper design system as a [ThemeExtension]: colours and shadows for the
/// active theme (Paper day or Paper · Night). Read it with `context.paper`.
@immutable
class PaperTheme extends ThemeExtension<PaperTheme> {
  const PaperTheme({
    required this.colors,
    required this.shadows,
    required this.isNight,
  });

  final PaperColors colors;
  final PaperShadows shadows;
  final bool isNight;

  static const day = PaperTheme(
    colors: PaperColors.paper,
    shadows: PaperShadows.paper,
    isNight: false,
  );

  static const night = PaperTheme(
    colors: PaperColors.paperNight,
    shadows: PaperShadows.paperNight,
    isNight: true,
  );

  /// Paper and Night with small text raised to WCAG AA contrast.
  static final dayHighContrast = PaperTheme(
    colors: PaperColors.paperHighContrast,
    shadows: PaperShadows.paper,
    isNight: false,
  );
  static final nightHighContrast = PaperTheme(
    colors: PaperColors.paperNightHighContrast,
    shadows: PaperShadows.paperNight,
    isNight: true,
  );

  /// For e-ink screens (B12.7): black on pure white, without shadows. The few
  /// greys are for what can't be a line or text.
  static const eInk = PaperTheme(
    colors: PaperColors(
      bg: _white,
      surface: _white,
      ink: _black,
      textBody: _black,
      textSecondary: _black,
      textTertiary: _black,
      textFaint: _black,
      line: _black,
      lineStrong: _black,
      lineButton: _black,
      track: Color(0xFFAAAAAA),
      accent: _black,
      onAccent: _white,
      progressSoft: Color(0xFF555555),
      highlight: Color(0xFFDDDDDD),
      dropCap: _black,
      sheet: _white,
      sheetBorder: _black,
      handle: _black,
      fillSubtle: Color(0xFFEEEEEE),
      accentSoft: Color(0xFFDDDDDD),
      glow: Color(0x00000000),
    ),
    shadows: PaperShadows(
      coverGrid: PaperShadow([]),
      coverCard: PaperShadow([]),
      coverHero: PaperShadow([]),
      sheet: PaperShadow([]),
      thumb: PaperShadow([]),
    ),
    isNight: false,
  );
  static const _white = Color(0xFFFFFFFF);
  static const _black = Color(0xFF000000);

  /// This theme with [accent] (chosen in Settings) in place of its own.
  PaperTheme accented(AppAccent accent, {bool highContrast = false}) =>
      copyWith(
        colors: accent.apply(
          colors,
          night: isNight,
          highContrast: highContrast,
        ),
      );

  /// Pressed state: darken ~8% by day, lighten ~8% at night.
  Color pressed(Color c) => Color.lerp(
    c,
    isNight ? const Color(0xFFFFFFFF) : const Color(0xFF000000),
    PaperMotion.pressedShift,
  )!;

  @override
  PaperTheme copyWith({
    PaperColors? colors,
    PaperShadows? shadows,
    bool? isNight,
  }) => PaperTheme(
    colors: colors ?? this.colors,
    shadows: shadows ?? this.shadows,
    isNight: isNight ?? this.isNight,
  );

  @override
  PaperTheme lerp(covariant PaperTheme? other, double t) {
    if (other == null) return this;
    return PaperTheme(
      colors: PaperColors.lerp(colors, other.colors, t),
      shadows: t < 0.5 ? shadows : other.shadows,
      isNight: t < 0.5 ? isNight : other.isNight,
    );
  }
}

extension PaperContext on BuildContext {
  PaperTheme get paper => Theme.of(this).extension<PaperTheme>()!;
  PaperColors get colors => paper.colors;
}

/// Builds Material [ThemeData] whose defaults match the Paper tokens, so stock
/// widgets (dialogs, menus, text fields, selection) fit in without per-use styling.
ThemeData buildPaperTheme(PaperTheme paper) {
  final c = paper.colors;
  final brightness = paper.isNight ? Brightness.dark : Brightness.light;

  TextStyle ink(TextStyle s) => s.copyWith(color: c.ink);
  TextStyle secondary(TextStyle s) => s.copyWith(color: c.textSecondary);

  return ThemeData(
    useMaterial3: true,
    brightness: brightness,
    fontFamily: PaperFonts.sans,
    scaffoldBackgroundColor: c.bg,
    canvasColor: c.bg,
    dividerColor: c.line,
    splashFactory: NoSplash.splashFactory,
    highlightColor: Colors.transparent,
    colorScheme: ColorScheme(
      brightness: brightness,
      primary: c.accent,
      onPrimary: c.onAccent,
      secondary: c.progressSoft,
      onSecondary: c.onAccent,
      error: paper.isNight ? const Color(0xFFE8826A) : const Color(0xFFA3341F),
      onError: c.onAccent,
      surface: c.bg,
      onSurface: c.ink,
      onSurfaceVariant: c.textSecondary,
      surfaceContainerLowest: c.bg,
      surfaceContainerLow: c.surface,
      surfaceContainer: c.surface,
      surfaceContainerHigh: c.sheet,
      surfaceContainerHighest: c.sheet,
      outline: c.lineButton,
      outlineVariant: c.line,
    ),
    textTheme: TextTheme(
      displayLarge: ink(PaperText.screenTitle),
      displayMedium: ink(PaperText.detailTitle),
      headlineMedium: ink(PaperText.cardTitle),
      titleLarge: ink(PaperText.sectionTitle),
      titleMedium: ink(PaperText.listItem),
      bodyLarge: PaperText.description.copyWith(color: c.textBody),
      bodyMedium: secondary(PaperText.body),
      bodySmall: PaperText.small.copyWith(color: c.textFaint),
      labelLarge: PaperText.button,
      labelMedium: secondary(PaperText.label),
      labelSmall: PaperText.eyebrow.copyWith(color: c.textTertiary),
    ),
    textSelectionTheme: TextSelectionThemeData(
      cursorColor: c.accent,
      selectionColor: c.highlight,
      selectionHandleColor: c.accent,
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: c.sheet,
      modalBackgroundColor: c.sheet,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(PaperRadius.sheet),
        side: BorderSide(color: c.sheetBorder),
      ),
      dragHandleColor: c.handle,
      dragHandleSize: const Size(36, 4),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: c.sheet,
      surfaceTintColor: Colors.transparent,
      textStyle: PaperText.body.copyWith(color: c.ink),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(PaperRadius.control),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: c.sheet,
      surfaceTintColor: Colors.transparent,
      titleTextStyle: ink(PaperText.sectionTitle),
      contentTextStyle: PaperText.body.copyWith(color: c.textBody),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: c.fillSubtle,
      hintStyle: PaperText.meta.copyWith(color: c.textTertiary),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(PaperRadius.control),
        borderSide: BorderSide.none,
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(PaperRadius.control),
        borderSide: BorderSide(color: c.accent, width: 1.5),
      ),
    ),
    extensions: [paper],
  );
}
