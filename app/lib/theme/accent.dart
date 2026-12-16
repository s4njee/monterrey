import 'dart:ui';

import 'tokens.g.dart';

/// The app's accent colour, chosen in Settings and kept on this device. Red is
/// the default; Copper is the original Paper accent (amber at night).
///
/// Each accent has a Paper, a Night and a high-contrast Paper shade. All reach
/// 4.5:1 or more on the Paper and Night page and sheet colours, and against
/// the text drawn on them (`onAccent`).
enum AppAccent {
  red('Red', Color(0xFFB3261E), Color(0xFFF07A6A), Color(0xFF8E1B15)),
  copper('Copper', Color(0xFFB4532A), Color(0xFFE0A04A), Color(0xFFA24B26)),
  blue('Blue', Color(0xFF2F5F9E), Color(0xFF8EB8EE), Color(0xFF244C80)),
  green('Green', Color(0xFF3E6B39), Color(0xFF8DC285), Color(0xFF30552C)),
  plum('Plum', Color(0xFF84407F), Color(0xFFD79AD2), Color(0xFF6A3266));

  const AppAccent(this.label, this.day, this.night, this.dayHighContrast);

  final String label;
  final Color day;
  final Color night;
  final Color dayHighContrast;

  static const fallback = AppAccent.red;

  static AppAccent byName(String? name) => AppAccent.values.firstWhere(
    (a) => a.name == name,
    orElse: () => fallback,
  );

  /// The swatch shown in Settings.
  Color swatch({required bool night}) => night ? this.night : day;

  /// [colors] with this accent and the colours drawn from it. Copper returns
  /// [colors] unchanged, so the original palettes stay exactly as designed.
  PaperColors apply(
    PaperColors colors, {
    required bool night,
    bool highContrast = false,
  }) {
    if (this == AppAccent.copper) return colors;
    final accent = night ? this.night : (highContrast ? dayHighContrast : day);
    return colors.copyWith(
      accent: accent,
      progressSoft: Color.lerp(accent, colors.bg, night ? 0.15 : 0.3),
      accentSoft: accent.withValues(alpha: night ? 0.16 : 0.12),
      glow: accent.withValues(alpha: night ? 0.2 : 0),
    );
  }
}
