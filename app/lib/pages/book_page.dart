import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../data/models.dart';
import '../data/session.dart';
import '../theme/paper_theme.dart';
import '../ui/book_cover.dart';
import '../ui/paper_widgets.dart';
import 'common.dart';
import 'download_widgets.dart';
import 'reader_page.dart';
import 'reading_marks_sheet.dart';

enum _BookAction {
  want,
  reading,
  finished,
  collection,
  download,
  next,
  remove,
  info,
}

class BookPage extends StatefulWidget {
  const BookPage({
    super.key,
    required this.session,
    required this.summary,
    this.offline = false,
    this.onClose,
    this.onChanged,
  });
  final Session session;
  final Book summary;
  final bool offline;

  /// Set when Book Detail is a pane beside the library (TAB-10): its top
  /// button closes the pane instead of going back.
  final VoidCallback? onClose;

  /// Called after reading or changing the book, so a library still on screen
  /// beside it can show the new status and progress.
  final VoidCallback? onChanged;

  @override
  State<BookPage> createState() => _BookPageState();
}

class _BookPageState extends State<BookPage> {
  Session get session => widget.session;
  late Future<Book> _detail = _load(widget.summary);
  bool _expanded = false;
  bool _busy = false;
  String? _error;
  VoidCallback? _retryAction;

  Future<void> _read(
    Book book, {
    Chapter? chapter,
    Json? startAt,
    bool stream = false,
  }) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ReaderPage(
          session: session,
          book: book,
          chapter: chapter,
          startAt: startAt,
          restart:
              chapter == null && startAt == null && book.status == 'finished',
          streamComic: stream,
        ),
      ),
    );
    widget.onChanged?.call();
    if (mounted) _reload(book);
  }

  Future<Book> _load(Book book) async => widget.offline && book.file.isNotEmpty
      ? session.withLocalState(book)
      : session.detail(book);

  void _reload(Book book) {
    final detail = _load(book);
    setState(() {
      _detail = detail;
    });
  }

  Future<void> _action(_BookAction action, Book book) async {
    setState(() {
      _busy = true;
      _error = null;
      _retryAction = null;
    });
    try {
      switch (action) {
        case _BookAction.want:
        case _BookAction.reading:
        case _BookAction.finished:
          await session.setStatus(book, action.name);
        case _BookAction.download:
          // Joins the download queue; the row under the title shows how it goes.
          await session.queueDownload(book);
        case _BookAction.next:
          final queued = await session.downloadNext(book);
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(switch (queued) {
                  0 => 'The next books are already downloaded, or finished.',
                  1 => '1 book added to your downloads.',
                  _ => '$queued books added to your downloads.',
                }),
              ),
            );
          }
        case _BookAction.remove:
          await session.removeDownload(book);
        case _BookAction.info:
          await showDialog<void>(
            context: context,
            builder: (context) => AlertDialog(
              title: const Text('Book info'),
              content: Text(
                [
                  book.file['name'],
                  '${book.format.toUpperCase()} · ${sizeLabel(book.size)}',
                  book.file['library'],
                ].nonNulls.join('\n'),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('Close'),
                ),
              ],
            ),
          );
        case _BookAction.collection:
          await _collection(book);
      }
      if (action != _BookAction.info) widget.onChanged?.call();
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = errorMessage(error, 'Could not update this book.');
          _retryAction = () => unawaited(_action(action, book));
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _collection(Book book) async {
    final collections = session.collections();
    final selection = await showDialog<(String, bool)>(
      context: context,
      builder: (_) => _CollectionDialog(
        members: {
          for (final entry in collections.entries)
            entry.key: entry.value.any((item) => item.id == book.id),
        },
      ),
    );
    if (selection == null || !mounted) return;
    final (name, remove) = selection;
    await session.setCollection(book, name, remove: remove);
  }

  void _readingMarks(Book book) => showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (context) => ReadingMarksSheet(
      session: session,
      book: book,
      onOpen: (locator) {
        Navigator.pop(context);
        _read(book, startAt: locator);
      },
    ),
  );

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      left: widget.onClose == null,
      child: ListenableBuilder(
        listenable: session.syncUpdates,
        builder: (context, _) => FutureBuilder(
          future: _detail,
          builder: (context, snapshot) {
            final raw = snapshot.data;
            final book = raw == null ? null : session.withLocalState(raw);
            final gutter = pageGutter(context);
            return Column(
              children: [
                Padding(
                  padding: EdgeInsets.fromLTRB(gutter - 8, 12, gutter - 8, 0),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      if (widget.onClose case final close?)
                        TextButton.icon(
                          icon: const Icon(Icons.close, size: 20),
                          onPressed: close,
                          label: const Text('Close'),
                        )
                      else
                        TextButton.icon(
                          icon: const Icon(Icons.chevron_left, size: 20),
                          onPressed: () => Navigator.pop(context),
                          label: const Text('Library'),
                        ),
                      if (book != null)
                        PopupMenuButton<_BookAction>(
                          tooltip: 'Book actions',
                          enabled: !_busy,
                          onSelected: (action) =>
                              unawaited(_action(action, book)),
                          itemBuilder: (context) => [
                            const PopupMenuItem(
                              value: _BookAction.want,
                              child: Text('Mark as want to read'),
                            ),
                            const PopupMenuItem(
                              value: _BookAction.reading,
                              child: Text('Mark as reading'),
                            ),
                            const PopupMenuItem(
                              value: _BookAction.finished,
                              child: Text('Mark as finished'),
                            ),
                            const PopupMenuItem(
                              value: _BookAction.collection,
                              child: Text('Add to collection'),
                            ),
                            if (session.downloaded(book))
                              const PopupMenuItem(
                                value: _BookAction.remove,
                                child: Text('Remove download'),
                              )
                            else if (session.downloads.item(
                                  session.account,
                                  book,
                                ) ==
                                null)
                              const PopupMenuItem(
                                value: _BookAction.download,
                                child: Text('Download'),
                              ),
                            if (book.series.isNotEmpty &&
                                book.seriesIndex != null)
                              const PopupMenuItem(
                                value: _BookAction.next,
                                child: Text('Download next 3 in series'),
                              ),
                            const PopupMenuItem(
                              value: _BookAction.info,
                              child: Text('Book info'),
                            ),
                          ],
                          icon: const Icon(Icons.more_horiz),
                        ),
                    ],
                  ),
                ),
                if (snapshot.hasError)
                  Padding(
                    padding: EdgeInsets.all(gutter),
                    child: InlineError(
                      message: errorMessage(
                        snapshot.error!,
                        'Could not load book details.',
                      ),
                      onRetry: () => _reload(widget.summary),
                    ),
                  )
                else if (book == null)
                  const Expanded(
                    child: Center(child: CircularProgressIndicator()),
                  )
                else
                  Expanded(
                    child: ListView(
                      padding: EdgeInsets.fromLTRB(gutter, 24, gutter, 32),
                      children: [
                        _hero(book),
                        ListenableBuilder(
                          listenable: session.downloads,
                          builder: (context, _) {
                            final item = session.downloads.item(
                              session.account,
                              book,
                            );
                            if (item == null) return const SizedBox.shrink();
                            return Padding(
                              padding: const EdgeInsets.only(top: 16),
                              child: DownloadControls(
                                session: session,
                                item: item,
                              ),
                            );
                          },
                        ),
                        if (_error != null) ...[
                          const SizedBox(height: 16),
                          InlineError(message: _error!, onRetry: _retryAction),
                        ],
                        if (book.description.isNotEmpty) ...[
                          const SizedBox(height: 30),
                          LayoutBuilder(
                            builder: (context, constraints) {
                              final style = Theme.of(context)
                                  .textTheme
                                  .bodyLarge!;
                              final painter = TextPainter(
                                text: TextSpan(
                                  text: book.description,
                                  style: style,
                                ),
                                textDirection: Directionality.of(context),
                                textScaler: MediaQuery.textScalerOf(context),
                                maxLines: 8,
                              )..layout(maxWidth: constraints.maxWidth);
                              final overflow = painter.didExceedMaxLines;
                              painter.dispose();
                              return Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    book.description,
                                    style: style,
                                    maxLines: _expanded ? null : 8,
                                    overflow: _expanded
                                        ? null
                                        : TextOverflow.ellipsis,
                                  ),
                                  if (overflow)
                                    TextButton(
                                      onPressed: () => setState(
                                        () => _expanded = !_expanded,
                                      ),
                                      child: Text(_expanded ? 'Less' : 'More'),
                                    ),
                                ],
                              );
                            },
                          ),
                        ],
                        if (book.contents.isNotEmpty) ...[
                          const SizedBox(height: 28),
                          const Eyebrow('Contents'),
                          const SizedBox(height: 8),
                          ChapterRows(
                            chapters: book.contents,
                            position: locatorPosition(book.locator) ?? 0,
                            pageLabels: book.pageLabels,
                            onSelected: (chapter) =>
                                _read(book, chapter: chapter),
                          ),
                        ],
                      ],
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    ),
  );

  Widget _hero(Book book) => LayoutBuilder(
    builder: (context, constraints) {
      final wide = constraints.maxWidth >= 520;
      final c = context.colors;
      final detail = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(book.title, style: Theme.of(context).textTheme.displayMedium),
          if (book.subtitle.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              book.subtitle,
              style: PaperText.subtitle.copyWith(color: c.textSecondary),
            ),
          ],
          const SizedBox(height: 8),
          Text(
            [
              book.author,
              if (book.year != null) '${book.year}',
            ].where((part) => part.isNotEmpty).join(' · '),
          ),
          const SizedBox(height: 16),
          Wrap(
            spacing: 18,
            runSpacing: 8,
            children: [
              _stat('${book.pageCount}', 'pages'),
              if (book.countsPages)
                _stat('${book.pagesLeft}', 'pages left')
              else if (book.wordCount > 0)
                _stat(
                  durationLabel(book.minutesLeft(session.wordsPerMinute)),
                  'left',
                ),
              if (!book.paged)
                _stat('${session.highlights(book.id).length}', 'quotes'),
            ],
          ),
          const SizedBox(height: 16),
          Wrap(
            spacing: 10,
            runSpacing: 8,
            children: [
              PillButton.primary(
                label: book.status == 'finished'
                    ? 'Read again'
                    : book.opened > 0 || book.progress > 0
                    ? 'Continue · ${(book.progress * 100).round()}%'
                    : 'Start reading',
                onPressed: _busy ? null : () => _read(book),
              ),
              PillButton.secondary(
                label: 'Reading marks',
                onPressed: () => _readingMarks(book),
              ),
              if (book.comic && !session.downloaded(book))
                PillButton.secondary(
                  label: 'Read online',
                  onPressed: _busy ? null : () => _read(book, stream: true),
                ),
            ],
          ),
        ],
      );
      final artwork = BookArt(
        book: book,
        session: session,
        size: CoverSize.hero,
        width: wide ? 190 : 148,
      );
      return wide
          ? Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                artwork,
                const SizedBox(width: 30),
                Expanded(child: detail),
              ],
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(child: artwork),
                const SizedBox(height: 20),
                detail,
              ],
            );
    },
  );

  Widget _stat(String value, String label) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(
        value,
        style: PaperText.statValue.copyWith(color: context.colors.ink),
      ),
      Text(
        label,
        style: PaperText.caption.copyWith(color: context.colors.textTertiary),
      ),
    ],
  );
}

class _CollectionDialog extends StatefulWidget {
  const _CollectionDialog({required this.members});
  final Map<String, bool> members;

  @override
  State<_CollectionDialog> createState() => _CollectionDialogState();
}

class _CollectionDialogState extends State<_CollectionDialog> {
  final _name = TextEditingController();

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _add() {
    final name = _name.text.trim();
    if (name.isNotEmpty) Navigator.pop(context, (name, false));
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Add to collection'),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final entry in widget.members.entries)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(entry.key),
              trailing: Icon(
                entry.value
                    ? Icons.remove_circle_outline
                    : Icons.add_circle_outline,
              ),
              onTap: () => Navigator.pop(context, (entry.key, entry.value)),
            ),
          TextField(
            controller: _name,
            maxLength: 80,
            decoration: const InputDecoration(labelText: 'New collection name'),
            onSubmitted: (_) => _add(),
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      TextButton(onPressed: _add, child: const Text('Add')),
    ],
  );
}
