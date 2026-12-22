import 'package:material_ui/material_ui.dart';

/// Lightness turned over with the hues kept: CSS `invert(1) hue-rotate(180deg)`
/// is 1 minus this times the colour.
const _turned = [
  [-0.574, 1.430, 0.144],
  [0.426, 0.430, 0.144],
  [0.426, 1.430, -0.856],
];

/// The colours of a dark PDF page (backlog B6.3) as a 4x5 matrix, as Flutter's
/// [ColorFilter.matrix] and Android take it: white paper becomes [bg], black
/// text [ink], and figures keep their hues. Null when the theme is light. The
/// web reader does the same (web/src/reader/pdfColours.ts); the cases are in
/// design/pdf-colours.json.
List<double>? darkPdfColours(Color bg, Color ink) {
  if (bg.computeLuminance() >= ink.computeLuminance()) return null;
  final page = [bg.r, bg.g, bg.b];
  final text = [ink.r, ink.g, ink.b];
  return [
    for (var c = 0; c < 3; c++) ...[
      for (var from = 0; from < 3; from++)
        -(text[c] - page[c]) * _turned[c][from],
      0,
      text[c] * 255,
    ],
    0, 0, 0, 1, 0, //
  ];
}
