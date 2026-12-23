import 'package:material_ui/material_ui.dart';

import '../data/reading_marks.dart';
import '../theme/paper_theme.dart';

/// The sign in the corner of a page with a bookmark or a page note (B4.2).
class MarkCorner extends StatelessWidget {
  const MarkCorner({super.key, required this.here, required this.onTap});

  final Set<ReadingMarkKind> here;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final bookmark = here.contains(ReadingMarkKind.bookmark);
    final note = here.contains(ReadingMarkKind.pageNote);
    final c = context.colors;
    return Semantics(
      button: true,
      label: bookmark && note
          ? 'This page has a bookmark and a note'
          : bookmark
          ? 'This page is bookmarked'
          : 'This page has a note',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.only(left: 10, right: 4, bottom: 10),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (note)
                Padding(
                  padding: const EdgeInsets.only(top: 5),
                  child: Icon(Icons.sticky_note_2, size: 20, color: c.accent),
                ),
              if (bookmark)
                CustomPaint(
                  size: const Size(16, 26),
                  painter: _Ribbon(c.accent),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Ribbon extends CustomPainter {
  const _Ribbon(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) => canvas.drawPath(
    Path()
      ..lineTo(size.width, 0)
      ..lineTo(size.width, size.height)
      ..lineTo(size.width / 2, size.height - 6)
      ..lineTo(0, size.height)
      ..close(),
    Paint()..color = color,
  );

  @override
  bool shouldRepaint(_Ribbon old) => old.color != color;
}
