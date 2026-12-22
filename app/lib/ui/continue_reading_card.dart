import 'package:material_ui/material_ui.dart';

import '../theme/paper_theme.dart';
import 'book_cover.dart';
import 'paper_widgets.dart';

/// "Continue reading" card at the top of the Library (README §1.3).
class ContinueReadingCard extends StatelessWidget {
  const ContinueReadingCard({
    super.key,
    required this.title,
    required this.author,
    required this.meta,
    required this.progress,
    this.cover,
    this.onTap,
    this.onLongPress,
    this.onSecondaryTapUp,
  });

  final String title;
  final String author;

  /// e.g. "Book II · Chapter 11 · 23 min left in chapter".
  final String meta;
  final double progress;
  final ImageProvider? cover;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final GestureTapUpCallback? onSecondaryTapUp;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Semantics(
      button: true,
      label: 'Continue reading $title, ${(progress * 100).round()} percent',
      child: GestureDetector(
        onTap: onTap,
        onLongPress: onLongPress,
        onSecondaryTapUp: onSecondaryTapUp,
        child: Container(
          padding: const EdgeInsets.all(PaperSpace.s22),
          decoration: BoxDecoration(
            color: c.surface,
            borderRadius: BorderRadius.circular(PaperRadius.card),
          ),
          child: Row(
            children: [
              HoverLift(
                child: BookCover(
                  title: title,
                  author: author,
                  image: cover,
                  size: CoverSize.card,
                ),
              ),
              const SizedBox(width: PaperSpace.s22),
              Expanded(
                child: ExcludeSemantics(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Eyebrow('Continue reading', color: c.accent),
                      const SizedBox(height: PaperSpace.s6),
                      Text(
                        softHyphenate(title),
                        style: PaperText.cardTitle.copyWith(color: c.ink),
                      ),
                      const SizedBox(height: PaperSpace.s6),
                      Text(
                        meta,
                        style: PaperText.body.copyWith(color: c.textSecondary),
                      ),
                      const SizedBox(height: PaperSpace.s16),
                      Row(
                        children: [
                          Expanded(child: PaperProgressBar(value: progress)),
                          const SizedBox(width: PaperSpace.s12),
                          Text(
                            '${(progress * 100).round()}%',
                            style: PaperText.status.copyWith(
                              color: c.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
