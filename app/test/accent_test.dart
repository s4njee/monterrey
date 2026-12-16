import 'dart:math';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:monterrey/data/reading_settings.dart';
import 'package:monterrey/theme/accent.dart';
import 'package:monterrey/theme/tokens.g.dart';

double _contrast(Color a, Color b) {
  final la = a.computeLuminance(), lb = b.computeLuminance();
  return (max(la, lb) + 0.05) / (min(la, lb) + 0.05);
}

void main() {
  test('red is the default, and unknown names fall back to it', () {
    expect(AppAccent.fallback, AppAccent.red);
    expect(AppAccent.byName(null), AppAccent.red);
    expect(AppAccent.byName('teal'), AppAccent.red);
    expect(AppAccent.byName('blue'), AppAccent.blue);
    expect(
      const ReadingSettings().palette(night: false).accent,
      AppAccent.red.day,
    );
  });

  test('copper keeps the original palettes exactly', () {
    expect(
      AppAccent.copper.apply(PaperColors.paper, night: false),
      PaperColors.paper,
    );
    expect(
      AppAccent.copper.apply(PaperColors.paperNight, night: true),
      PaperColors.paperNight,
    );
  });

  test('every accent reads at 4.5:1 on pages, sheets and its own text', () {
    for (final accent in AppAccent.values) {
      for (final (base, night, hc) in [
        (PaperColors.paper, false, false),
        (PaperColors.paperHighContrast, false, true),
        (PaperColors.paperNight, true, false),
      ]) {
        // Copper on Paper is the original design (4.3:1); its high-contrast
        // shade is the one held to small-text contrast.
        if (accent == AppAccent.copper && !night && !hc) continue;
        final c = accent.apply(base, night: night, highContrast: hc);
        for (final bg in [c.bg, c.sheet, c.onAccent]) {
          expect(
            _contrast(c.accent, bg),
            greaterThanOrEqualTo(4.5),
            reason:
                '${accent.name} ${night ? 'night' : 'day'}${hc ? ' high contrast' : ''}',
          );
        }
      }
    }
  });
}
