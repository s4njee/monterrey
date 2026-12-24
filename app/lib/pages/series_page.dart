// A series (backlog B10.1): its books in order, what to read next, how much is
// read, and which numbers are missing (B10.11).
import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../data/keep_ready.dart';
import '../data/models.dart';
import '../data/series.dart';
import '../data/session.dart';
import '../theme/paper_theme.dart';
import '../ui/book_cover.dart';
import '../ui/paper_widgets.dart';
import 'book_actions.dart';
import 'book_page.dart';
import 'choose_books.dart';
import 'common.dart';
import 'download_widgets.dart';
import 'reader_page.dart';
import 'shelf_items.dart';
import 'track_series.dart';

class SeriesPage extends StatefulWidget {
  const SeriesPage({super.key, required this.session, required this.id});

  final Session session;
  final String id;

  @override
  State<SeriesPage> createState() => _SeriesPageState();
}

class _SeriesPageState extends State<SeriesPage> {
  SeriesDetail? _series;
  String? _error;
  bool _busy = false;
  Map<String, Book>? _chosen;
  Json? _tracker;

  Session get session => widget.session;

  @override
  void initState() {
    super.initState();
    session.syncUpdates.addListener(_localState);
    session.downloads.completed.addListener(_localState);
    unawaited(_showSaved());
    unawaited(_load());
    unawaited(_loadTracker());
  }

  @override
  void dispose() {
    session.syncUpdates.removeListener(_localState);
    session.downloads.completed.removeListener(_localState);
    super.dispose();
  }

  /// What was read, here or on another device, shows at once.
  void _localState() {
    final series = _series;
    if (series == null || !mounted) return;
    setState(
      () => _series = series.withBooks([
        for (final book in series.items) session.withLocalState(book),
      ]),
    );
  }

  /// The series as it was last seen, until the server answers.
  Future<void> _showSaved() async {
    try {
      final saved = await session.savedSeries(widget.id);
      if (saved != null && mounted && _series == null) {
        setState(() => _series = saved);
      }
    } catch (_) {
      // The server's answer is on its way.
    }
  }

  Future<void> _load() async {
    try {
      final series = await session.seriesDetail(widget.id);
      if (mounted) {
        setState(() {
          _series = series;
          _error = null;
        });
      }
    } catch (error) {
      if (mounted) {
        setState(
          () => _error = errorMessage(error, 'Could not load this series.'),
        );
      }
    }
  }

  /// Offers AniList to readers who connected it (B12.8).
  Future<void> _loadTracker() async {
    try {
      final tracker = await session.api?.tracker();
      if (mounted && tracker?['name'] != '' && tracker?['connectPage'] != '') {
        setState(() => _tracker = tracker);
      }
    } catch (_) {} // offline, or an older server
  }

  Future<void> _open(Widget page) async {
    await Navigator.of(context)
        .push(MaterialPageRoute<void>(builder: (_) => page));
    if (mounted) await _load();
  }

  Future<void> _mark(SeriesDetail series) async {
    final read = !series.done;
    setState(() => _busy = true);
    try {
      await session.setStatuses(
        read
            ? series.items.where((b) => b.status != 'finished')
            : [...series.items],
        read ? 'finished' : '',
      );
      if (mounted) {
        say(context, 'All marked as ${read ? 'read' : 'not started'}.');
      }
    } catch (_) {
      if (mounted) say(context, 'Could not mark this series. Try again.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _toggle(Book book) => setState(() {
    final chosen = _chosen ??= {};
    if (chosen.remove(book.id) == null) chosen[book.id] = book;
  });

  @override
  Widget build(BuildContext context) {
    final series = _series;
    final gutter = pageGutter(context);
    final tablet = MediaQuery.sizeOf(context).width >= 600;
    final chosen = _chosen;
    return PopScope(
      canPop: chosen == null,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) setState(() => _chosen = null);
      },
      child: Scaffold(
        bottomNavigationBar: chosen == null || series == null
            ? null
            : SelectionBar(
                session: session,
                books: [...chosen.values],
                shown: series.items,
                onChoose: (books) => setState(
                  () => _chosen = {for (final book in books) book.id: book},
                ),
                onChanged: () => setState(() => _chosen = null),
                onClose: () => setState(() => _chosen = null),
              ),
        body: SafeArea(
          bottom: chosen == null,
          child: RefreshIndicator(
            onRefresh: _load,
            child: CustomScrollView(
              physics: const AlwaysScrollableScrollPhysics(),
              slivers: [
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(gutter - 8, 12, gutter - 8, 0),
                  sliver: SliverToBoxAdapter(
                    child: Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: TextButton.icon(
                        icon: const Icon(Icons.chevron_left, size: 20),
                        onPressed: () => Navigator.of(context).maybePop(),
                        label: const Text('Back'),
                      ),
                    ),
                  ),
                ),
                if (_error != null)
                  SliverPadding(
                    padding: EdgeInsets.all(gutter),
                    sliver: SliverToBoxAdapter(
                      child: InlineError(message: _error!, onRetry: _load),
                    ),
                  )
                else if (series == null)
                  const SliverFillRemaining(
                    child: Center(child: CircularProgressIndicator()),
                  ),
                if (series != null) ...[
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(gutter, 24, gutter, 0),
                    sliver: SliverToBoxAdapter(child: _hero(series)),
                  ),
                  for (final (name, books) in seriesSections(
                    series.items,
                    series.kind,
                  )) ...[
                    SliverPadding(
                      padding: EdgeInsets.fromLTRB(gutter, 28, gutter, 12),
                      sliver: SliverToBoxAdapter(child: _heading(name, books)),
                    ),
                    SliverPadding(
                      padding: EdgeInsets.symmetric(horizontal: gutter),
                      sliver: SliverShelf(
                        count: books.length,
                        layout: ShelfLayout.titles,
                        cover: tablet ? 130 : 96,
                        spacing: tablet ? 22 : 14,
                        tile: (i) => _tile(series, books[i]),
                      ),
                    ),
                  ],
                  const SliverPadding(padding: EdgeInsets.only(bottom: 28)),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  ReadySource _ready(SeriesDetail series) =>
      ReadySource(ReadyKind.series, widget.id, series.name);

  Widget _heading(String name, List<Book> books) {
    final have = name == 'Specials'
        ? ''
        : haveText(books.map((b) => b.chapter ?? b.volume ?? b.seriesIndex));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          header: true,
          child: Text(name, style: Theme.of(context).textTheme.titleLarge),
        ),
        if (have.isNotEmpty)
          Text(
            have,
            style: PaperText.caption.copyWith(
              color: context.colors.textSecondary,
            ),
          ),
      ],
    );
  }

  Widget _tile(SeriesDetail series, Book book) => ShelfTile.book(
    session,
    book,
    title: seriesLabel(book, series.kind),
    layout: ShelfLayout.titles,
    chosen: _chosen?.containsKey(book.id),
    onTap: (_) => _chosen != null
        ? _toggle(book)
        : _open(BookPage(session: session, summary: book)),
    onLongPress: () => _toggle(book),
    onMenu: (at) => showBookMenu(context, session, book, at, () {
      if (mounted) unawaited(_load());
    }),
  );

  Widget _hero(SeriesDetail series) => LayoutBuilder(
    builder: (context, constraints) {
      final wide = constraints.maxWidth >= 520;
      final c = context.colors;
      final next = series.next;
      final started = series.finished > 0 || series.started > 0;
      final detail = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(series.name, style: Theme.of(context).textTheme.displayMedium),
          const SizedBox(height: 8),
          Text(
            [
              series.years,
              series.count,
              series.library,
            ].where((part) => part.isNotEmpty).join(' · '),
            style: PaperText.meta.copyWith(color: c.textSecondary),
          ),
          if (series.progress > 0) ...[
            const SizedBox(height: 12),
            PaperProgressBar(value: series.progress),
          ],
          const SizedBox(height: 16),
          Wrap(
            spacing: 10,
            runSpacing: 8,
            children: [
              if (next != null)
                PillButton.primary(
                  label:
                      '${started ? 'Continue' : 'Start'} · '
                      '${seriesLabel(next, series.kind)}',
                  onPressed: () => _open(
                    ReaderPage(
                      session: session,
                      book: next,
                      streamComic: next.comic && !session.downloaded(next),
                    ),
                  ),
                ),
              if (session.mayDownload &&
                  series.items.any((book) => !session.downloaded(book)))
                PillButton.secondary(
                  label: 'Download',
                  onPressed: () =>
                      unawaited(downloadBooks(context, session, series.items)),
                ),
              if (session.authenticated &&
                  (!series.done || session.keepsReady(_ready(series))))
                KeepReadyChip(session: session, source: _ready(series)),
              PillButton.secondary(
                label: series.done
                    ? 'Mark all as not started'
                    : 'Mark all as read',
                onPressed: _busy ? null : () => _mark(series),
              ),
              if (_tracker case final tracker?)
                PillButton.secondary(
                  label: tracks(tracker, widget.id)
                      ? 'On AniList'
                      : 'Send to AniList…',
                  onPressed: () => showTracker(
                    context,
                    session.api!,
                    tracker,
                    id: widget.id,
                    name: series.name,
                    onChanged: (now) {
                      if (mounted) setState(() => _tracker = now);
                    },
                  ),
                ),
              PillButton.secondary(
                label: 'Choose books…',
                onPressed: () => setState(() => _chosen = {}),
              ),
            ],
          ),
          if (series.description.isNotEmpty) ...[
            const SizedBox(height: 20),
            Text(
              series.description,
              style: Theme.of(context).textTheme.bodyLarge,
              maxLines: 8,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ],
      );
      final artwork = BookArt(
        book: series.art,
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
}
