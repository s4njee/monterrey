import 'package:material_ui/material_ui.dart';

import '../theme/paper_theme.dart';

const highlightColors = {
  'paper': 'Paper',
  'rose': 'Rose',
  'sage': 'Sage',
  'lavender': 'Lavender',
};

Color highlightTint(PaperColors colors, String name) => switch (name) {
  'rose' =>
    colors.bg.computeLuminance() < 0.2
        ? const Color(0xFF69423D)
        : const Color(0xFFF2CBC0),
  'sage' =>
    colors.bg.computeLuminance() < 0.2
        ? const Color(0xFF405139)
        : const Color(0xFFD5E1B9),
  'lavender' =>
    colors.bg.computeLuminance() < 0.2
        ? const Color(0xFF594865)
        : const Color(0xFFE3D4EE),
  _ => Color.alphaBlend(colors.highlight, colors.bg),
};

/// A highlight's colour over a PDF's page. The page is multiplied by it before a
/// dark theme turns it dark, so it turns with it and the text stays clear.
Color pdfHighlightTint(String name) => switch (name) {
  'rose' => const Color(0xFFF8C3B9),
  'sage' => const Color(0xFFD2E5B2),
  'lavender' => const Color(0xFFE1CFF3),
  _ => const Color(0xFFFCE7A2),
};
