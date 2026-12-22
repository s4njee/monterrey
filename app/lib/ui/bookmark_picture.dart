import 'package:material_ui/material_ui.dart';

import '../data/models.dart';
import '../data/session.dart';
import '../theme/paper_theme.dart';

/// A bookmarked comic page's small picture (B8.9), or a bookmark icon until
/// it arrives, or when it can't be had.
class BookmarkPicture extends StatefulWidget {
  const BookmarkPicture({
    super.key,
    required this.session,
    required this.book,
    required this.page,
    this.width = 44,
  });
  final Session session;
  final Book book;
  final int page;
  final double width;

  @override
  State<BookmarkPicture> createState() => _BookmarkPictureState();
}

class _BookmarkPictureState extends State<BookmarkPicture> {
  late var _bytes = widget.session.bookmarkPicture(widget.book, widget.page);

  @override
  void didUpdateWidget(BookmarkPicture old) {
    super.didUpdateWidget(old);
    if (old.book.id != widget.book.id || old.page != widget.page) {
      _bytes = widget.session.bookmarkPicture(widget.book, widget.page);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final width = widget.width;
    final icon = Center(
      child: Icon(Icons.bookmark_outline, color: c.textTertiary),
    );
    return SizedBox(
      width: width,
      height: width * 1.5,
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border.all(color: c.line),
          borderRadius: BorderRadius.circular(3),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(3),
          child: FutureBuilder(
            future: _bytes,
            builder: (context, snapshot) => switch (snapshot.data) {
              final bytes? => Image.memory(
                bytes,
                key: const ValueKey('bookmark-picture'),
                fit: BoxFit.cover,
                alignment: Alignment.topCenter,
                cacheWidth: (width * 3).round(),
                errorBuilder: (_, _, _) => icon,
              ),
              null => icon,
            },
          ),
        ),
      ),
    );
  }
}
