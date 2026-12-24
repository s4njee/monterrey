import 'package:material_ui/material_ui.dart';

import '../theme/paper_theme.dart';
import 'sized_image.dart';

/// The three cover sizes in the design, each with its own radius, shadow and
/// placeholder typography.
enum CoverSize { grid, card, hero }

/// Inserts soft hyphens (U+00AD) at likely syllable boundaries in long words, so
/// narrow placeholder covers break "Middle-march" rather than "Middlema-rch".
/// A rough English heuristic (V-CV and VC-CV splits), which is enough for
/// placeholder titles. Real cover art is used whenever the book has it.
String softHyphenate(String text, {int minWord = 8, int minFragment = 3}) {
  bool vowel(String ch) => 'aeiouyàáâäèéêëìíîïòóôöùúûü'.contains(ch);
  return text.splitMapJoin(
    RegExp(r'[^\s\-]+'),
    onMatch: (m) {
      final word = m[0]!;
      if (word.length < minWord || word.contains('­')) return word;
      final w = word.toLowerCase();
      final out = StringBuffer();
      var last = 0;
      for (var i = minFragment; i <= w.length - minFragment; i++) {
        if (i - last < minFragment || i + 1 >= w.length) continue;
        final vcv = vowel(w[i - 1]) && !vowel(w[i]) && vowel(w[i + 1]);
        final vccv =
            i >= 2 &&
            vowel(w[i - 2]) &&
            !vowel(w[i - 1]) &&
            !vowel(w[i]) &&
            vowel(w[i + 1]) &&
            w[i - 1] != w[i];
        if (vcv || vccv) {
          out
            ..write(word.substring(last, i))
            ..write('­');
          last = i;
        }
      }
      out.write(word.substring(last));
      return out.toString();
    },
    onNonMatch: (s) => s,
  );
}

/// A book cover: real art when [image] is set, otherwise a typographic
/// placeholder in the mockup style. Always has the tighter spine-side radius,
/// an inset spine band and a drop shadow.
class BookCover extends StatelessWidget {
  const BookCover({
    super.key,
    required this.title,
    this.author,
    this.image,
    this.size = CoverSize.grid,
    this.width,
  });

  final String title;
  final String? author;
  final ImageProvider? image;
  final CoverSize size;

  /// Fixed width; height follows. Grid covers default to filling their cell at 2:3.
  final double? width;

  static const _fixed = {
    CoverSize.card: Size(110, 162),
    CoverSize.hero: Size(190, 284),
  };

  /// Deterministic placeholder colours for a title (FNV-1a hash into the palette).
  static (Color, Color) placeholderColors(String title) {
    var h = 0x811c9dc5;
    for (final unit in title.toLowerCase().codeUnits) {
      h = ((h ^ unit) * 0x01000193) & 0xFFFFFFFF;
    }
    return coverPalette[h % coverPalette.length];
  }

  @override
  Widget build(BuildContext context) {
    final p = context.paper;
    final shadow = switch (size) {
      CoverSize.grid => p.shadows.coverGrid,
      CoverSize.card => p.shadows.coverCard,
      CoverSize.hero => p.shadows.coverHero,
    };
    final radius = switch (size) {
      CoverSize.grid => PaperRadius.coverGrid,
      CoverSize.card => PaperRadius.coverCard,
      CoverSize.hero => PaperRadius.coverHero,
    };

    final fixed = _fixed[size];
    final w = width ?? fixed?.width;

    Widget cover = DecoratedBox(
      decoration: BoxDecoration(borderRadius: radius, boxShadow: shadow.outer),
      child: ClipRRect(
        borderRadius: radius,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (image != null)
              LayoutBuilder(
                builder: (context, box) => Image(
                  // Another book's cover never stands in while this one loads,
                  // but this one does while it's decoded at another size.
                  key: ValueKey(image),
                  gaplessPlayback: true,
                  image: CoveringImage.at(
                    image!,
                    box.biggest,
                    MediaQuery.devicePixelRatioOf(context),
                  ),
                  fit: BoxFit.cover,
                  errorBuilder: (_, _, _) => _placeholder(),
                ),
              )
            else
              _placeholder(),
            // Inset spine band along the left edge.
            Positioned(
              left: 0,
              top: 0,
              bottom: 0,
              width: shadow.spineWidth,
              child: ColoredBox(color: shadow.spineColor),
            ),
          ],
        ),
      ),
    );

    cover = AspectRatio(
      aspectRatio: fixed != null ? fixed.aspectRatio : 2 / 3,
      child: cover,
    );
    if (w != null) cover = SizedBox(width: w, child: cover);
    return Semantics(
      image: true,
      label: author == null ? 'Cover of $title' : 'Cover of $title by $author',
      child: ExcludeSemantics(child: cover),
    );
  }

  /// Cover width each size was designed at; placeholder type scales from it.
  static const _designWidth = {
    CoverSize.grid: 121.0,
    CoverSize.card: 110.0,
    CoverSize.hero: 190.0,
  };

  Widget _placeholder() {
    final (bg, fg) = placeholderColors(title);
    final (
      pad,
      titleSize,
      titleHeight,
      authorSize,
      authorTracking,
    ) = switch (size) {
      CoverSize.grid => (const EdgeInsets.all(10), 13.0, 1.15, 8.0, 0.10),
      CoverSize.card => (
        const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
        16.0,
        1.1,
        9.0,
        0.12,
      ),
      CoverSize.hero => (
        const EdgeInsets.symmetric(horizontal: 18, vertical: 22),
        28.0,
        1.05,
        10.0,
        0.14,
      ),
    };
    // A drawing of a cover, so its words don't grow with the device's text:
    // the title is beside it, or read out from its label.
    return MediaQuery.withNoTextScaling(
      child: ColoredBox(
        color: bg,
        child: LayoutBuilder(
          builder: (context, box) {
            // Scale type and padding with the rendered width (e.g. a smaller hero on phones),
            // never below 70% so labels stay legible.
            final k = (box.maxWidth / _designWidth[size]!).clamp(0.7, 1.6);
            final tSize = titleSize * k;
            final aSize = authorSize * k;
            return Padding(
              padding: pad * k,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Flexible(
                    child: Text(
                      softHyphenate(title),
                      overflow: TextOverflow.fade,
                      style: PaperText.coverTitle.copyWith(
                        fontSize: tSize,
                        height: titleHeight,
                        color: fg,
                        fontVariations: [
                          const FontVariation('wght', 500),
                          FontVariation('opsz', tSize.clamp(7, 72)),
                        ],
                      ),
                    ),
                  ),
                  const Spacer(),
                  if (author != null) ...[
                    if (size == CoverSize.hero)
                      Container(
                        width: 28 * k,
                        height: 1,
                        margin: EdgeInsets.only(bottom: 10 * k),
                        color: fg.withValues(alpha: 0.6),
                      ),
                    Text(
                      author!.toUpperCase(),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: PaperText.coverAuthor.copyWith(
                        fontSize: aSize,
                        letterSpacing: aSize * authorTracking,
                        color: fg,
                      ),
                    ),
                  ],
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

/// A cover lifts a little under a mouse or trackpad pointer (B5.4).
class HoverLift extends StatefulWidget {
  const HoverLift({super.key, required this.child});

  final Widget child;

  @override
  State<HoverLift> createState() => _HoverLiftState();
}

class _HoverLiftState extends State<HoverLift> {
  bool _over = false;

  @override
  Widget build(BuildContext context) => MouseRegion(
    opaque: false,
    onEnter: (_) => setState(() => _over = true),
    onExit: (_) => setState(() => _over = false),
    child: AnimatedScale(
      scale: _over ? 1.03 : 1,
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : const Duration(milliseconds: 120),
      curve: Curves.easeOut,
      child: widget.child,
    ),
  );
}
