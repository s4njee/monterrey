import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../data/filters.dart';
import '../data/models.dart';
import '../data/series.dart';
import '../data/session.dart';
import '../reader/reading_place.dart';
import '../theme/paper_theme.dart';
import '../ui/book_cover.dart';
import '../ui/paper_widgets.dart';
import 'book_actions.dart';
import 'browse_page.dart';
import 'common.dart';
import 'diary.dart';
import 'download_widgets.dart';
import 'reader_page.dart';
import 'reading_marks_sheet.dart';
import 'koreader_place.dart';
import 'series_page.dart';

class BookPage extends StatefulWidget {
  const BookPage({
    super.key,
    required this.session,
    required this.summary,
    this.offline = false,
    this.order = '',
    this.onClose,
    this.onChanged,
  });
  final Session session;
  final Book summary;
  final bool offline;

  /// What it was opened from, for the book after it (B10.2): a decade's or a
  /// reading list's query, or '' for its series.
  final String order;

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
          order: widget.order,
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

  Future<void> _action(BookAction action, Book book) async {
    setState(() {
      _busy = true;
      _error = null;
      _retryAction = null;
    });
    try {
      final changed = await runBookAction(context, session, book, action);
      if (changed) widget.onChanged?.call();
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
                          label: const Text('Back'),
                        ),
                      if (book != null)
                        PopupMenuButton<BookAction>(
                          tooltip: 'Book actions',
                          enabled: !_busy,
                          onSelected: (action) =>
                              unawaited(_action(action, book)),
                          itemBuilder: (context) => bookMenu(session, book),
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
                        if (book.credits case final credits
                            when credits.isNotEmpty) ...[
                          const SizedBox(height: 28),
                          const Eyebrow('Who made it'),
                          const SizedBox(height: 8),
                          for (final (label, names, role) in credits)
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 3),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  SizedBox(
                                    width: 104,
                                    child: Text(
                                      label,
                                      style: PaperText.caption.copyWith(
                                        color: context.colors.textSecondary,
                                      ),
                                    ),
                                  ),
                                  Expanded(
                                    child: Wrap(
                                      spacing: 14,
                                      children: [
                                        for (final name in names)
                                          _credit(name, role),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                        ],
                        ..._about(book),
                        const SizedBox(height: 28),
                        BookDiary(session: session, book: book),
                        if (book.contents.isNotEmpty) ...[
                          const SizedBox(height: 28),
                          const Eyebrow('Contents'),
                          const SizedBox(height: 8),
                          ChapterRows(
                            chapters: book.contents,
                            length: ReadingPlace(
                              book,
                              session.wordsPerMinute,
                            ).chapterLength,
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

  /// Its people, genres and so on, each leading to everything else by them
  /// (B10.5).
  List<Widget> _about(Book book) {
    // A comic's credits have them already.
    final terms = [
      if (!book.comic)
        for (final role in browseRoles.keys)
          for (final name in book.termsOf(role)) (role, name),
    ];
    if (terms.isEmpty) return const [];
    return [
      const SizedBox(height: 28),
      const Eyebrow('More like this'),
      const SizedBox(height: 8),
      Wrap(
        spacing: 8,
        children: [
          for (final (role, name) in terms)
            ActionChip(
              label: Text(name),
              onPressed: () => openTerm(context, session, role, name),
            ),
        ],
      ),
    ];
  }

  /// A name in a comic's credits, leading to everything else by it.
  Widget _credit(String name, String? role) {
    final style = PaperText.body.copyWith(
      color: role == null ? context.colors.ink : context.colors.accent,
    );
    if (role == null) return Text(name, style: style);
    return Semantics(
      button: true,
      child: InkWell(
        onTap: () => openTerm(context, session, role, name),
        child: Text(name, style: style),
      ),
    );
  }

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
          if (book.series.isNotEmpty && book.seriesId.isNotEmpty)
            TextButton(
              style: TextButton.styleFrom(padding: EdgeInsets.zero),
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) =>
                      SeriesPage(session: session, id: book.seriesId),
                ),
              ),
              child: Text(
                book.special || book.seriesIndex == null
                    ? book.series
                    : '${book.series} · ${numberText(book.seriesIndex!)}',
              ),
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
              if (!book.paged || book.pdf)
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
          if (session.api case final api? when !widget.offline)
            KoreaderPlace(
              api: api,
              book: book,
              onOpen: (locator) => unawaited(
                _read(
                  book,
                  startAt: locator,
                  stream: book.comic && !session.downloaded(book),
                ),
              ),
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
