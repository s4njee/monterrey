import 'package:material_ui/material_ui.dart';

import '../theme/paper_theme.dart';

const highlightColors = {
  'paper': 'Paper',
  'rose': 'Rose',
  'sage': 'Sage',
  'lavender': 'Lavender',
};

/// The colours by the names the reader gave them (B7.3), or their own.
Map<String, String> colorLabels(Map<String, String> given) => {
  ...highlightColors,
  for (final MapEntry(:key, :value) in given.entries)
    if (highlightColors.containsKey(key)) key: value,
};

/// How a quote shows its style in a list.
TextStyle? quoteStyle(PaperColors colors, String color, bool underlined) =>
    underlined
    ? TextStyle(
        decoration: TextDecoration.underline,
        decorationColor: highlightLine(colors, color),
        decorationThickness: 2,
      )
    : null;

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

/// A line under the words (B7.3), on a page of [colors].
Color highlightLine(PaperColors colors, String name) =>
    _line(name, colors.bg.computeLuminance() < 0.2);

/// The same over a PDF's page, which a dark theme turns with it.
Color pdfHighlightLine(String name) => _line(name, false);

Color _line(String name, bool dark) => switch (name) {
  'rose' => dark ? const Color(0xFFE08975) : const Color(0xFFC4604C),
  'sage' => dark ? const Color(0xFFA3BC69) : const Color(0xFF6F8A35),
  'lavender' => dark ? const Color(0xFFB795D6) : const Color(0xFF8A5FB0),
  _ => dark ? const Color(0xFFD9A452) : const Color(0xFFC08A2E),
};

/// A highlight's colour over a PDF's page. The page is multiplied by it before a
/// dark theme turns it dark, so it turns with it and the text stays clear.
Color pdfHighlightTint(String name) => switch (name) {
  'rose' => const Color(0xFFF8C3B9),
  'sage' => const Color(0xFFD2E5B2),
  'lavender' => const Color(0xFFE1CFF3),
  _ => const Color(0xFFFCE7A2),
};

/// A note in a list, with a bar in its highlight's colour at its start (B7.10).
class HighlightBar extends StatelessWidget {
  const HighlightBar({super.key, required this.color, required this.child});
  final String color;
  final Widget child;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      border: BorderDirectional(
        start: BorderSide(
          width: 4,
          color: switch (color) {
            'rose' => const Color(0xFFE9AD9D),
            'sage' => const Color(0xFFB9CB8C),
            'lavender' => const Color(0xFFCCB2DF),
            _ => const Color(0xFFE6C796),
          },
        ),
        bottom: BorderSide(color: context.colors.line),
      ),
    ),
    child: child,
  );
}
