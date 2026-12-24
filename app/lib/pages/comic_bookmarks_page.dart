import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../data/models.dart';
import '../data/reading_marks.dart';
import '../data/session.dart';
import '../theme/paper_theme.dart';
import '../ui/bookmark_picture.dart';
import 'reader_page.dart';

/// Bookmarks from every comic, each with a picture of its page (B8.9).
class ComicBookmarksPage extends StatefulWidget {
  const ComicBookmarksPage({super.key, required this.session});
  final Session session;

  @override
  State<ComicBookmarksPage> createState() => _ComicBookmarksPageState();
}

class _ComicBookmarksPageState extends State<ComicBookmarksPage> {
  Session get session => widget.session;
  late Future<List<(Book, List<ReadingMark>)>> _comics = _load();

  Future<List<(Book, List<ReadingMark>)>> _load() async {
    final all = await session.allBookmarks();
    final comics = await Future.wait(
      all.entries.map((entry) async {
        final book = await session.bookById(entry.key);
        return book == null || !book.comic || session.private.hides(book)
            ? null
            : (book, entry.value);
      }),
    );
    // The comic bookmarked last comes first.
    return comics.nonNulls.toList()
      ..sort((a, b) => b.$2.first.createdAt.compareTo(a.$2.first.createdAt));
  }

  @override
  void initState() {
    super.initState();
    session.readingMarksUpdates.addListener(_reload);
    session.syncUpdates.addListener(_reload);
  }

  @override
  void dispose() {
    session.readingMarksUpdates.removeListener(_reload);
    session.syncUpdates.removeListener(_reload);
    super.dispose();
  }

  void _reload() {
    if (!mounted) return;
    setState(() {
      _comics = _load();
    });
  }

  Future<void> _open(Book book, Json locator) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) =>
            ReaderPage(session: session, book: book, startAt: locator),
      ),
    );
    _reload();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          tooltip: 'Back',
          onPressed: () => Navigator.pop(context),
        ),
        title: const Text('Comic bookmarks'),
      ),
      body: FutureBuilder(
        future: _comics,
        builder: (context, snapshot) {
          final comics = snapshot.data;
          if (snapshot.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          if (comics == null || comics.isEmpty) {
            return Center(
              child: Text(
                'Bookmarks in comics show here, with a picture of the page.',
                style: PaperText.meta.copyWith(color: c.textSecondary),
                textAlign: TextAlign.center,
              ),
            );
          }
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
            children: [
              for (final (book, marks) in comics) ...[
                Padding(
                  padding: const EdgeInsets.only(top: 16, bottom: 8),
                  child: Text(
                    book.title,
                    style: PaperText.cardTitle,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                Wrap(
                  spacing: 12,
                  runSpacing: 12,
                  children: [
                    for (final mark in marks)
                      _bookmark(
                        book,
                        mark,
                        markLocationLabel(book, mark.locator),
                      ),
                  ],
                ),
              ],
            ],
          );
        },
      ),
    );
  }

  Widget _bookmark(Book book, ReadingMark mark, String label) {
    final c = context.colors;
    final page = locatorPosition(mark.locator);
    return Semantics(
      button: true,
      label: '${book.title}, $label',
      excludeSemantics: true,
      onTap: () => unawaited(_open(book, mark.locator)),
      child: InkWell(
        key: ValueKey('bookmark-${book.id}-${mark.id}'),
        borderRadius: BorderRadius.circular(4),
        onTap: () => unawaited(_open(book, mark.locator)),
        child: SizedBox(
          width: 96,
          child: Column(
            children: [
              if (page != null && page > 0)
                BookmarkPicture(
                  session: session,
                  book: book,
                  page: page,
                  width: 96,
                )
              else
                const SizedBox(
                  width: 96,
                  height: 144,
                  child: Icon(Icons.bookmark_outline),
                ),
              const SizedBox(height: 4),
              Text(
                label,
                style: PaperText.status.copyWith(color: c.textSecondary),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
