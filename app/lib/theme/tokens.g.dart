// GENERATED from design/tokens.json by tools/gen_tokens.dart. Do not edit.
// dart format off
// ignore_for_file: public_member_api_docs


import 'package:flutter/painting.dart';

/// Colour tokens for one app theme.
class PaperColors {
  const PaperColors({
    required this.bg,
    required this.surface,
    required this.ink,
    required this.textBody,
    required this.textSecondary,
    required this.textTertiary,
    required this.textFaint,
    required this.line,
    required this.lineStrong,
    required this.lineButton,
    required this.track,
    required this.accent,
    required this.onAccent,
    required this.progressSoft,
    required this.highlight,
    required this.dropCap,
    required this.sheet,
    required this.sheetBorder,
    required this.handle,
    required this.fillSubtle,
    required this.accentSoft,
    required this.glow,
  });

  final Color bg;
  final Color surface;
  final Color ink;
  final Color textBody;
  final Color textSecondary;
  final Color textTertiary;
  final Color textFaint;
  final Color line;
  final Color lineStrong;
  final Color lineButton;
  final Color track;
  final Color accent;
  final Color onAccent;
  final Color progressSoft;
  final Color highlight;
  final Color dropCap;
  final Color sheet;
  final Color sheetBorder;
  final Color handle;
  final Color fillSubtle;
  final Color accentSoft;
  final Color glow;

  static const paper = PaperColors(
    bg: Color(0xFFF5EEE1),
    surface: Color(0xFFEDE3D1),
    ink: Color(0xFF3B2A1E),
    textBody: Color(0xFF4D3A2C),
    textSecondary: Color(0xFF7A6553),
    textTertiary: Color(0xFF9A8571),
    textFaint: Color(0xFFA8957F),
    line: Color(0xFFE6DAC6),
    lineStrong: Color(0xFFE0D4BF),
    lineButton: Color(0xFFD8C8AD),
    track: Color(0xFFDCCDB4),
    accent: Color(0xFFB4532A),
    onAccent: Color(0xFFFFF8EE),
    progressSoft: Color(0xFFC98A5C),
    highlight: Color(0xFFF0D9B8),
    dropCap: Color(0xFF6B3A2A),
    sheet: Color(0xFFEDE3D1),
    sheetBorder: Color(0x143B2A1E),
    handle: Color(0x333B2A1E),
    fillSubtle: Color(0x0F3B2A1E),
    accentSoft: Color(0x1FB4532A),
    glow: Color(0x00B4532A),
  );
  static const paperNight = PaperColors(
    bg: Color(0xFF110C09),
    surface: Color(0xFF1B1410),
    ink: Color(0xFFECDCC0),
    textBody: Color(0xFFD9C4A0),
    textSecondary: Color(0xFFA08A6C),
    textTertiary: Color(0xFF8A7458),
    textFaint: Color(0xFF6E5C46),
    line: Color(0xFF2A2019),
    lineStrong: Color(0x2EECDCC0),
    lineButton: Color(0xFF3A2D22),
    track: Color(0xFF2E2319),
    accent: Color(0xFFE0A04A),
    onAccent: Color(0xFF22170E),
    progressSoft: Color(0xFFC98A3E),
    highlight: Color(0x3DE0A04A),
    dropCap: Color(0xFFC9A46C),
    sheet: Color(0xFF1E1712),
    sheetBorder: Color(0x14ECDCC0),
    handle: Color(0x33ECDCC0),
    fillSubtle: Color(0x0FECDCC0),
    accentSoft: Color(0x29E0A04A),
    glow: Color(0x33E0A04A),
  );

  /// Used when the OS asks for more contrast: small text at WCAG AA.
  static final paperHighContrast = paper.copyWith(textSecondary: Color(0xFF76614F), textTertiary: Color(0xFF746150), textFaint: Color(0xFF73614F), accent: Color(0xFFA24B26));
  static final paperNightHighContrast = paperNight.copyWith(textTertiary: Color(0xFF9C876B), textFaint: Color(0xFF99886F));

  PaperColors copyWith({Color? bg, Color? surface, Color? ink, Color? textBody, Color? textSecondary, Color? textTertiary, Color? textFaint, Color? line, Color? lineStrong, Color? lineButton, Color? track, Color? accent, Color? onAccent, Color? progressSoft, Color? highlight, Color? dropCap, Color? sheet, Color? sheetBorder, Color? handle, Color? fillSubtle, Color? accentSoft, Color? glow}) => PaperColors(
        bg: bg ?? this.bg,
        surface: surface ?? this.surface,
        ink: ink ?? this.ink,
        textBody: textBody ?? this.textBody,
        textSecondary: textSecondary ?? this.textSecondary,
        textTertiary: textTertiary ?? this.textTertiary,
        textFaint: textFaint ?? this.textFaint,
        line: line ?? this.line,
        lineStrong: lineStrong ?? this.lineStrong,
        lineButton: lineButton ?? this.lineButton,
        track: track ?? this.track,
        accent: accent ?? this.accent,
        onAccent: onAccent ?? this.onAccent,
        progressSoft: progressSoft ?? this.progressSoft,
        highlight: highlight ?? this.highlight,
        dropCap: dropCap ?? this.dropCap,
        sheet: sheet ?? this.sheet,
        sheetBorder: sheetBorder ?? this.sheetBorder,
        handle: handle ?? this.handle,
        fillSubtle: fillSubtle ?? this.fillSubtle,
        accentSoft: accentSoft ?? this.accentSoft,
        glow: glow ?? this.glow,
      );

  static PaperColors lerp(PaperColors a, PaperColors b, double t) => PaperColors(
        bg: Color.lerp(a.bg, b.bg, t)!,
        surface: Color.lerp(a.surface, b.surface, t)!,
        ink: Color.lerp(a.ink, b.ink, t)!,
        textBody: Color.lerp(a.textBody, b.textBody, t)!,
        textSecondary: Color.lerp(a.textSecondary, b.textSecondary, t)!,
        textTertiary: Color.lerp(a.textTertiary, b.textTertiary, t)!,
        textFaint: Color.lerp(a.textFaint, b.textFaint, t)!,
        line: Color.lerp(a.line, b.line, t)!,
        lineStrong: Color.lerp(a.lineStrong, b.lineStrong, t)!,
        lineButton: Color.lerp(a.lineButton, b.lineButton, t)!,
        track: Color.lerp(a.track, b.track, t)!,
        accent: Color.lerp(a.accent, b.accent, t)!,
        onAccent: Color.lerp(a.onAccent, b.onAccent, t)!,
        progressSoft: Color.lerp(a.progressSoft, b.progressSoft, t)!,
        highlight: Color.lerp(a.highlight, b.highlight, t)!,
        dropCap: Color.lerp(a.dropCap, b.dropCap, t)!,
        sheet: Color.lerp(a.sheet, b.sheet, t)!,
        sheetBorder: Color.lerp(a.sheetBorder, b.sheetBorder, t)!,
        handle: Color.lerp(a.handle, b.handle, t)!,
        fillSubtle: Color.lerp(a.fillSubtle, b.fillSubtle, t)!,
        accentSoft: Color.lerp(a.accentSoft, b.accentSoft, t)!,
        glow: Color.lerp(a.glow, b.glow, t)!,
      );
}

/// Page palettes offered in the reading settings sheet.
enum ReaderPageTheme {
  paper('Paper', Color(0xFFF5EEE1), Color(0xFF3B2A1E), isDark: false),
  sepia('Sepia', Color(0xFFE6D2AE), Color(0xFF4A2F1C), isDark: false),
  dusk('Dusk', Color(0xFF4A3A30), Color(0xFFE9D6B6), isDark: true),
  night('Night', Color(0xFF110C09), Color(0xFFECDCC0), isDark: true);

  const ReaderPageTheme(this.label, this.bg, this.ink, {required this.isDark});
  final String label;
  final Color bg;
  final Color ink;
  final bool isDark;
}

abstract final class PaperWarmth {
  static const int minKelvin = 1800;
  static const int maxKelvin = 6500;
  static const List<Color> gradient = [
    Color(0xFFCFD6DC),
    Color(0xFFF1D39A),
    Color(0xFFE08A3A),
  ];
}

/// Placeholder cover colours (background, foreground), picked by hashing the title.
const List<(Color, Color)> coverPalette = [
  (Color(0xFFC9A27A), Color(0xFF3B2414)),
  (Color(0xFF2F4A52), Color(0xFFE8DCC4)),
  (Color(0xFF5F6B42), Color(0xFFF3EAD6)),
  (Color(0xFF8C2F2A), Color(0xFFF5DCC8)),
  (Color(0xFFE3CFA8), Color(0xFF5A3520)),
  (Color(0xFF4A3A5A), Color(0xFFEFDCC8)),
  (Color(0xFF3B2A1E), Color(0xFFE8C99A)),
  (Color(0xFFD78A4F), Color(0xFF2E1A0E)),
  (Color(0xFF6B3A2A), Color(0xFFF2DCC0)),
];

abstract final class PaperFonts {
  static const serif = 'Literata';
  static const sans = 'DM Sans';
}

/// Text styles without colour; apply colours from [PaperColors].
/// Styles marked "uppercase" must have their text upper-cased by the caller.
abstract final class PaperText {
  static const screenTitle = TextStyle(fontFamily: 'Literata', fontSize: 40.0, fontWeight: FontWeight.w500, fontVariations: [FontVariation('wght', 500.0), FontVariation('opsz', 40.0)], height: 1.0, letterSpacing: -0.4);
  static const detailTitle = TextStyle(fontFamily: 'Literata', fontSize: 36.0, fontWeight: FontWeight.w500, fontVariations: [FontVariation('wght', 500.0), FontVariation('opsz', 36.0)], height: 1.05, letterSpacing: -0.36);
  static const cardTitle = TextStyle(fontFamily: 'Literata', fontSize: 26.0, fontWeight: FontWeight.w500, fontVariations: [FontVariation('wght', 500.0), FontVariation('opsz', 26.0)], height: 1.15);
  static const sheetTitle = TextStyle(fontFamily: 'Literata', fontSize: 22.0, fontWeight: FontWeight.w400, fontVariations: [FontVariation('wght', 400.0), FontVariation('opsz', 22.0)]);
  static const sectionTitle = TextStyle(fontFamily: 'Literata', fontSize: 20.0, fontWeight: FontWeight.w500, fontVariations: [FontVariation('wght', 500.0), FontVariation('opsz', 20.0)]);
  static const readingBody = TextStyle(fontFamily: 'Literata', fontSize: 19.0, fontWeight: FontWeight.w400, fontVariations: [FontVariation('wght', 400.0), FontVariation('opsz', 19.0)], height: 1.65);
  static const subtitle = TextStyle(fontFamily: 'Literata', fontSize: 18.0, fontWeight: FontWeight.w400, fontVariations: [FontVariation('wght', 400.0), FontVariation('opsz', 18.0)], fontStyle: FontStyle.italic);
  static const description = TextStyle(fontFamily: 'Literata', fontSize: 16.0, fontWeight: FontWeight.w400, fontVariations: [FontVariation('wght', 400.0), FontVariation('opsz', 16.0)], height: 1.6);
  static const listItem = TextStyle(fontFamily: 'Literata', fontSize: 16.0, fontWeight: FontWeight.w400, fontVariations: [FontVariation('wght', 400.0), FontVariation('opsz', 16.0)]);
  static const readerAa = TextStyle(fontFamily: 'Literata', fontSize: 16.0, fontWeight: FontWeight.w500, fontVariations: [FontVariation('wght', 500.0), FontVariation('opsz', 16.0)]);
  static const readerTitle = TextStyle(fontFamily: 'Literata', fontSize: 14.0, fontWeight: FontWeight.w400, fontVariations: [FontVariation('wght', 400.0), FontVariation('opsz', 14.0)], fontStyle: FontStyle.italic);
  static const coverTitle = TextStyle(fontFamily: 'Literata', fontSize: 13.0, fontWeight: FontWeight.w500, fontVariations: [FontVariation('wght', 500.0), FontVariation('opsz', 13.0)], height: 1.15);
  static const dropCap = TextStyle(fontFamily: 'Literata', fontSize: 62.0, fontWeight: FontWeight.w500, fontVariations: [FontVariation('wght', 500.0), FontVariation('opsz', 62.0)], height: 0.85);
  static const statValue = TextStyle(fontFamily: 'DM Sans', fontSize: 16.0, fontWeight: FontWeight.w600, fontVariations: [FontVariation('wght', 600.0), FontVariation('opsz', 16.0)]);
  static const buttonPrimary = TextStyle(fontFamily: 'DM Sans', fontSize: 15.0, fontWeight: FontWeight.w600, fontVariations: [FontVariation('wght', 600.0), FontVariation('opsz', 15.0)]);
  static const button = TextStyle(fontFamily: 'DM Sans', fontSize: 15.0, fontWeight: FontWeight.w500, fontVariations: [FontVariation('wght', 500.0), FontVariation('opsz', 15.0)]);
  static const meta = TextStyle(fontFamily: 'DM Sans', fontSize: 15.0, fontWeight: FontWeight.w400, fontVariations: [FontVariation('wght', 400.0), FontVariation('opsz', 15.0)]);
  static const body = TextStyle(fontFamily: 'DM Sans', fontSize: 14.0, fontWeight: FontWeight.w400, fontVariations: [FontVariation('wght', 400.0), FontVariation('opsz', 14.0)]);
  static const tab = TextStyle(fontFamily: 'DM Sans', fontSize: 14.0, fontWeight: FontWeight.w500, fontVariations: [FontVariation('wght', 500.0), FontVariation('opsz', 14.0)]);
  static const nav = TextStyle(fontFamily: 'DM Sans', fontSize: 14.0, fontWeight: FontWeight.w500, fontVariations: [FontVariation('wght', 500.0), FontVariation('opsz', 14.0)]);
  static const avatar = TextStyle(fontFamily: 'DM Sans', fontSize: 14.0, fontWeight: FontWeight.w600, fontVariations: [FontVariation('wght', 600.0), FontVariation('opsz', 14.0)]);
  static const label = TextStyle(fontFamily: 'DM Sans', fontSize: 13.0, fontWeight: FontWeight.w500, fontVariations: [FontVariation('wght', 500.0), FontVariation('opsz', 13.0)]);
  static const caption = TextStyle(fontFamily: 'DM Sans', fontSize: 13.0, fontWeight: FontWeight.w400, fontVariations: [FontVariation('wght', 400.0), FontVariation('opsz', 13.0)]);
  static const status = TextStyle(fontFamily: 'DM Sans', fontSize: 12.0, fontWeight: FontWeight.w500, fontVariations: [FontVariation('wght', 500.0), FontVariation('opsz', 12.0)]);
  static const small = TextStyle(fontFamily: 'DM Sans', fontSize: 12.0, fontWeight: FontWeight.w400, fontVariations: [FontVariation('wght', 400.0), FontVariation('opsz', 12.0)]);
  static const eyebrow = TextStyle(fontFamily: 'DM Sans', fontSize: 11.0, fontWeight: FontWeight.w600, fontVariations: [FontVariation('wght', 600.0), FontVariation('opsz', 11.0)], letterSpacing: 1.32); // uppercase
  static const chapterLabel = TextStyle(fontFamily: 'DM Sans', fontSize: 11.0, fontWeight: FontWeight.w600, fontVariations: [FontVariation('wght', 600.0), FontVariation('opsz', 11.0)], letterSpacing: 1.76); // uppercase
  static const coverAuthor = TextStyle(fontFamily: 'DM Sans', fontSize: 8.0, fontWeight: FontWeight.w400, fontVariations: [FontVariation('wght', 400.0), FontVariation('opsz', 9.0)], letterSpacing: 0.8); // uppercase

  static const Set<String> uppercaseStyles = {'eyebrow', 'chapterLabel', 'coverAuthor'};
}

abstract final class PaperSpace {
  static const double gutterPage = 40.0;
  static const double gutterReading = 76.0;
  static const double gutterNav = 32.0;
  static const double gutterStatus = 28.0;
  static const double s6 = 6.0;
  static const double s8 = 8.0;
  static const double s10 = 10.0;
  static const double s12 = 12.0;
  static const double s14 = 14.0;
  static const double s16 = 16.0;
  static const double s18 = 18.0;
  static const double s22 = 22.0;
  static const double s24 = 24.0;
  static const double s28 = 28.0;
  static const double s30 = 30.0;
  static const double s34 = 34.0;
  static const double s52 = 52.0;
}

abstract final class PaperRadius {
  static const double bar = 2.0;
  /// Cover radius: tighter on the spine (left) side.
  static const BorderRadius coverGrid = BorderRadius.only(topLeft: Radius.circular(3.0), bottomLeft: Radius.circular(3.0), topRight: Radius.circular(6.0), bottomRight: Radius.circular(6.0));
  /// Cover radius: tighter on the spine (left) side.
  static const BorderRadius coverCard = BorderRadius.only(topLeft: Radius.circular(4.0), bottomLeft: Radius.circular(4.0), topRight: Radius.circular(8.0), bottomRight: Radius.circular(8.0));
  /// Cover radius: tighter on the spine (left) side.
  static const BorderRadius coverHero = BorderRadius.only(topLeft: Radius.circular(4.0), bottomLeft: Radius.circular(4.0), topRight: Radius.circular(10.0), bottomRight: Radius.circular(10.0));
  static const double swatch = 12.0;
  static const double control = 14.0;
  static const double card = 18.0;
  static const double iconButton = 20.0;
  static const double sheet = 22.0;
  static const double pill = 24.0;
}

/// A cover/sheet shadow: outer [BoxShadow]s plus an optional inset spine band.
class PaperShadow {
  const PaperShadow(this.outer, {this.spineWidth = 0, this.spineColor = const Color(0x00000000)});
  final List<BoxShadow> outer;
  final double spineWidth;
  final Color spineColor;
}

class PaperShadows {
  const PaperShadows({required this.coverGrid, required this.coverCard, required this.coverHero, required this.sheet, required this.thumb});
  final PaperShadow coverGrid;
  final PaperShadow coverCard;
  final PaperShadow coverHero;
  final PaperShadow sheet;
  final PaperShadow thumb;

  static const paper = PaperShadows(
    coverGrid: PaperShadow([BoxShadow(color: Color(0x263C1E0A), offset: Offset(0.0, 4.0), blurRadius: 10.0)], spineWidth: 3.0, spineColor: Color(0x26000000)),
    coverCard: PaperShadow([BoxShadow(color: Color(0x403C1E0A), offset: Offset(0.0, 8.0), blurRadius: 18.0)], spineWidth: 4.0, spineColor: Color(0x2E000000)),
    coverHero: PaperShadow([BoxShadow(color: Color(0x4D3C1E0A), offset: Offset(0.0, 18.0), blurRadius: 36.0)], spineWidth: 6.0, spineColor: Color(0x2E000000)),
    sheet: PaperShadow([BoxShadow(color: Color(0x263C1E0A), offset: Offset(0.0, -10.0), blurRadius: 40.0)]),
    thumb: PaperShadow([BoxShadow(color: Color(0x66000000), offset: Offset(0.0, 2.0), blurRadius: 6.0)]),
  );
  static const paperNight = PaperShadows(
    coverGrid: PaperShadow([BoxShadow(color: Color(0x263C1E0A), offset: Offset(0.0, 4.0), blurRadius: 10.0)], spineWidth: 3.0, spineColor: Color(0x26000000)),
    coverCard: PaperShadow([BoxShadow(color: Color(0x33E0A04A), offset: Offset(0.0, 0.0), blurRadius: 40.0), BoxShadow(color: Color(0x80000000), offset: Offset(0.0, 8.0), blurRadius: 18.0)], spineWidth: 4.0, spineColor: Color(0x40000000)),
    coverHero: PaperShadow([BoxShadow(color: Color(0x8C000000), offset: Offset(0.0, 18.0), blurRadius: 36.0)], spineWidth: 6.0, spineColor: Color(0x2E000000)),
    sheet: PaperShadow([BoxShadow(color: Color(0x80000000), offset: Offset(0.0, -10.0), blurRadius: 40.0)]),
    thumb: PaperShadow([BoxShadow(color: Color(0x66000000), offset: Offset(0.0, 2.0), blurRadius: 6.0)]),
  );
}

abstract final class PaperMotion {
  static const pageTurn = Duration(milliseconds: 250);
  static const chromeFade = Duration(milliseconds: 200);
  static const themeCrossfade = Duration(milliseconds: 300);
  static const double pressedShift = 0.08;
}

abstract final class PaperLayout {
  static const double compactBreakpoint = 600.0;
  static const int shelfColumnsTablet = 4;
  static const int shelfColumnsPhone = 3;
}
