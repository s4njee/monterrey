import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monterrey/data/reading_defaults.g.dart';
import 'package:monterrey/data/reading_settings.dart';
import 'package:monterrey/reader/epub_engine.dart';

import 'test_fonts.dart';

/// Line lengths on a small tablet (B3.10).
void main() {
  setUpAll(loadAppFonts);

  // Readium's standard gutter, by the width the view's padding leaves.
  double standard(double page) => page >= 1200
      ? 50
      : page >= 720
      ? 40
      : page >= 560
      ? 30
      : 20;

  /// The space beside the text, and the characters that fit a line.
  (double, double) measure(double width, MarginChoice margins, double px) {
    final size = ReadingDefaults.textSizePx.indexOf(px);
    final fit = EpubEngine.fit(
      width,
      ReadingSettings(margins: margins, textSize: size),
      1,
      1,
    );
    final side = fit.padding + fit.gutter * standard(width - 2 * fit.padding);
    const sample =
        'The evening light fell across the table, and she turned the page slowly; '
        'nothing in the letter was quite what anyone had expected of him.';
    final painter = TextPainter(
      text: TextSpan(
        text: sample,
        style: TextStyle(fontFamily: 'Literata', fontSize: px),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    final character = painter.width / sample.length;
    painter.dispose();
    return (side, (width - 2 * side) / character);
  }

  test('Normal holds 66 characters on an iPad mini held upright', () {
    for (final px in [17.0, 19.0, 21.0, 23.5]) {
      final (side, characters) = measure(744, MarginChoice.normal, px);
      expect(characters, closeTo(66, 1), reason: '$px px');
      expect(side, greaterThanOrEqualTo(16));
    }
    // Then the screen itself is too narrow, and the text stops 16 from its edge.
    final (side, characters) = measure(744, MarginChoice.normal, 26);
    expect(side, closeTo(16, 0.01));
    expect(characters, inInclusiveRange(58, 66));
  });

  test('margins are never smaller for a wider choice, nor on a phone', () {
    for (final px in ReadingDefaults.textSizePx) {
      final sides = [
        for (final m in MarginChoice.values) measure(744, m, px).$1,
      ];
      for (var i = 1; i < sides.length; i++) {
        expect(sides[i], greaterThanOrEqualTo(sides[i - 1] - 0.01));
      }
    }
    expect(measure(390, MarginChoice.normal, 19).$1, 24);
    // Narrow keeps its margins while the line still holds Normal's length.
    expect(measure(744, MarginChoice.narrow, 19).$1, 54);
  });
}
