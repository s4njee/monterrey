import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../data/api.dart';
import '../data/models.dart';
import '../data/session.dart';
import '../theme/paper_theme.dart';
import '../ui/book_cover.dart';
import '../ui/paper_widgets.dart';

double pageGutter(BuildContext context) =>
    MediaQuery.sizeOf(context).width >= 600 ? 40 : 20;

String errorMessage(Object error, String fallback) =>
    error is AppError ? error.message : fallback;

class InlineError extends StatelessWidget {
  const InlineError({
    super.key,
    required this.message,
    this.onRetry,
    this.onReport,
    this.onDismiss,
  });

  final String message;
  final VoidCallback? onRetry;
  final VoidCallback? onReport;
  final VoidCallback? onDismiss;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(16),
    decoration: BoxDecoration(
      color: context.colors.surface,
      borderRadius: BorderRadius.circular(12),
    ),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(message),
        if (onRetry != null || onReport != null || onDismiss != null)
          Wrap(
            spacing: 8,
            children: [
              if (onRetry != null)
                TextButton(onPressed: onRetry, child: const Text('Retry')),
              if (onReport != null)
                TextButton(onPressed: onReport, child: const Text('Report')),
              if (onDismiss != null)
                TextButton(onPressed: onDismiss, child: const Text('Dismiss')),
            ],
          ),
      ],
    ),
  );
}

class BookArt extends StatefulWidget {
  const BookArt({
    super.key,
    required this.book,
    required this.session,
    this.size = CoverSize.grid,
    this.width,
  });

  final Book book;
  final Session session;
  final CoverSize size;
  final double? width;

  @override
  State<BookArt> createState() => _BookArtState();
}

class _BookArtState extends State<BookArt> {
  bool get _large => widget.size == CoverSize.hero;
  Future<File?>? _cover;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(BookArt oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.book.cover(large: oldWidget.size == CoverSize.hero) !=
        widget.book.cover(large: _large)) {
      _load();
    }
  }

  void _load() => _cover = widget.session.cover(widget.book, large: _large);

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: _cover,
    builder: (context, snapshot) => BookCover(
      title: widget.book.title,
      author: widget.book.author,
      image: snapshot.data == null ? null : FileImage(snapshot.data!),
      size: widget.size,
      width: widget.width,
    ),
  );
}

class ChapterRows extends StatefulWidget {
  const ChapterRows({
    super.key,
    required this.chapters,
    required this.position,
    required this.onSelected,
    this.length,
    this.pageLabels = const [],
    this.printedPage,
  });
  final List<Chapter> chapters;
  final int position;

  /// How long a chapter of so many pages is, in words (B4.4).
  final String Function(int pages)? length;

  /// A PDF's printed page numbers, so pages read as the book prints them.
  final List<String> pageLabels;

  /// The printed page of an EPUB that's open at [position].
  final String? printedPage;
  final ValueChanged<Chapter> onSelected;

  @override
  State<ChapterRows> createState() => _ChapterRowsState();
}

class _ChapterRowsState extends State<ChapterRows> {
  Object _number(int page) =>
      page <= widget.pageLabels.length ? widget.pageLabels[page - 1] : page;

  final _expanded = <int>{};

  @override
  Widget build(BuildContext context) {
    final chapters = widget.chapters;
    final current = widget.position;
    final rows = <Widget>[];
    final ancestors = <int>[];
    for (var i = 0; i < chapters.length; i++) {
      final chapter = chapters[i];
      while (ancestors.isNotEmpty &&
          chapters[ancestors.last].level >= chapter.level) {
        ancestors.removeLast();
      }
      final visible = ancestors.every(_expanded.contains);
      final parent =
          i + 1 < chapters.length && chapters[i + 1].level > chapter.level;
      if (parent) ancestors.add(i);
      if (!visible) continue;
      final active =
          current > 0 &&
          chapter.start > 0 &&
          current >= chapter.start &&
          (chapter.pages == 0
              ? current == chapter.start
              : current < chapter.start + chapter.pages);
      final trailing = active
          ? 'Page ${widget.printedPage ?? _number(current)} · now'
          : current > chapter.start && chapter.start > 0
          ? 'Read'
          : null;
      final length = widget.length?.call(chapter.pages) ?? '';
      final detail = [
        if (chapter.start > 0) 'Page ${_number(chapter.start)}',
        if (length.isNotEmpty) length,
      ].join(' · ');
      final rowIndex = i;
      rows.add(
        Padding(
          padding: EdgeInsets.only(left: chapter.level.clamp(0, 4) * 14),
          child: Row(
            children: [
              Expanded(
                child: PaperListRow(
                  title: chapter.title,
                  detail: detail.isEmpty ? null : detail,
                  trailing: trailing,
                  onTap: () => widget.onSelected(chapter),
                ),
              ),
              if (parent)
                IconButton(
                  tooltip: _expanded.contains(i)
                      ? 'Collapse chapters'
                      : 'Expand chapters',
                  onPressed: () => setState(() {
                    if (!_expanded.remove(rowIndex)) _expanded.add(rowIndex);
                  }),
                  icon: Icon(
                    _expanded.contains(i)
                        ? Icons.expand_less
                        : Icons.expand_more,
                  ),
                ),
            ],
          ),
        ),
      );
    }
    return Column(children: rows);
  }
}
