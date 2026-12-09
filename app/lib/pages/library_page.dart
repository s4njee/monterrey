import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../data/api.dart';
import '../data/models.dart';
import '../data/session.dart';
import '../theme/paper_theme.dart';
import '../ui/continue_reading_card.dart';
import '../ui/paper_widgets.dart';
import 'all_notes_page.dart';
import 'book_page.dart';
import 'common.dart';
import 'reader_page.dart';
import 'settings_page.dart';

/// Book Detail opens beside the shelf, not over it, in landscape at 1000
/// points wide and over (TAB-10). Portrait and phones keep the full page.
bool bookDetailBeside(Size size) =>
    size.width >= 1000 && size.width > size.height;

/// The Book Detail pane's width beside the shelf.
double bookDetailPaneWidth(double width) => (width * 0.42).clamp(420, 560);

class LibraryPage extends StatefulWidget {
  const LibraryPage({super.key, required this.session});
  final Session session;

  @override
  State<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends State<LibraryPage> {
  static const _labels = ['Reading', 'Want to read', 'Finished', 'Collections'];
  static const _statuses = ['reading', 'want', 'finished'];
  static const _sorts = {
    'recent': 'Recent',
    'title': 'Title',
    'author': 'Author',
    'progress': 'Progress',
  };

  final _scroll = ScrollController();
  final _search = TextEditingController();
  Timer? _debounce;
  int _generation = 0;
  ModalRoute<dynamic>? _route;
  int _tab = -1;
  String _sort = 'recent';

  /// Cover width on the shelf, set with the size slider: one each for tablets
  /// and phones, since the same width doesn't suit both. The grid fits as many
  /// columns as the width allows, so rotating shows more covers, not bigger ones.
  final _coverWidths = {true: _coverTablet.$3, false: _coverPhone.$3};
  static const _coverTablet = (110.0, 300.0, 170.0); // min, max, default
  static const _coverPhone = (80.0, 190.0, 110.0);
  bool _searching = false;
  bool _loading = true;
  bool _loadingMore = false;
  bool _offline = false;
  String? _error;
  String? _cursor;
  String? _collection;
  Map<String, List<Book>> _collections = {};
  List<Book> _books = [];
  Book? _continue;
  String _continueMeta = '';

  /// The book shown in the pane beside the shelf, when there is room (TAB-10).
  Book? _pane;

  Session get session => widget.session;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_scrolled);
    session.syncUpdates.addListener(_syncChanged);
    session.downloads.addListener(_downloadsChanged);
    unawaited(_initialize());
  }

  Future<void> _initialize() async {
    try {
      _tab =
          (int.tryParse(
                    await session.local.setting(
                          session.account,
                          'libraryTab',
                        ) ??
                        '',
                  ) ??
                  -1)
              .clamp(-1, 3);
      final sort = await session.local.setting(session.account, 'librarySort');
      if (_sorts.containsKey(sort)) _sort = sort!;
      for (final tablet in [true, false]) {
        final (lo, hi, _) = tablet ? _coverTablet : _coverPhone;
        final saved = double.tryParse(
          await session.local.setting(session.account, _coverKey(tablet)) ?? '',
        );
        if (saved != null) _coverWidths[tablet] = saved.clamp(lo, hi);
      }
    } catch (_) {
      // Preferences can be retried when the shelf is refreshed.
    }
    if (mounted) await _load();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
  }

  static String _coverKey(bool tablet) =>
      tablet ? 'coverWidth.tablet' : 'coverWidth.phone';

  /// Small book, slider, large book: the shelf's cover size.
  Widget _coverSize(bool tablet) {
    final c = context.colors;
    final (lo, hi, _) = tablet ? _coverTablet : _coverPhone;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.menu_book, size: 14, color: c.textTertiary),
        SizedBox(
          width: tablet ? 150 : 92,
          child: Slider(
            value: _coverWidths[tablet]!,
            min: lo,
            max: hi,
            label: 'Cover size',
            semanticFormatterCallback: (v) =>
                '${((v - lo) / (hi - lo) * 100).round()}%',
            onChanged: (v) => setState(() => _coverWidths[tablet] = v),
            onChangeEnd: (v) => unawaited(
              session.local.setSetting(
                session.account,
                _coverKey(tablet),
                v.toStringAsFixed(0),
              ),
            ),
          ),
        ),
        Icon(Icons.menu_book, size: 22, color: c.textTertiary),
      ],
    );
  }

  @override
  void dispose() {
    session.syncUpdates.removeListener(_syncChanged);
    session.downloads.removeListener(_downloadsChanged);
    _debounce?.cancel();
    _scroll.dispose();
    _search.dispose();
    super.dispose();
  }

  String? get _status => _tab >= 0 && _tab < _statuses.length && !_searching
      ? _statuses[_tab]
      : null;
  bool get _showCollections => _tab == 3 && !_searching;
  String get _query => _searching ? _search.text.trim() : '';

  /// A download started from the pane beside the shelf finishes while the
  /// shelf is on screen: show its badge.
  void _downloadsChanged() {
    if (mounted && _pane != null) setState(() {});
  }

  void _syncChanged() {
    if (!_loading && mounted && _route?.isCurrent == true) {
      unawaited(_load(pullSync: false, showLoading: false));
    }
  }

  /// "Section · N min left in chapter" (or "Page N") for the Continue card.
  String _describeContinue(Book? book, Json? fromHome, Book? serverBook) {
    if (book == null) return '';
    final position = locatorPosition(book.locator) ?? 0;
    final chapter =
        book.chapterAt(position)?.title ??
        (book.id == serverBook?.id ? (fromHome?['chapter'] as String?) : null);
    final minutes =
        book.chapterMinutes(position, session.wordsPerMinute) ??
        (book.id == serverBook?.id
            ? (fromHome?['minutesLeftInChapter'] as int?)
            : null);
    return [
      if (chapter != null && chapter.isNotEmpty) chapter,
      if (minutes != null && minutes > 0) '$minutes min left in chapter',
      if (position > 0 && (chapter == null || chapter.isEmpty))
        'Page $position',
    ].join(' · ');
  }

  Future<void> _load({bool pullSync = true, bool showLoading = true}) async {
    final generation = ++_generation;
    setState(() {
      _loading = showLoading;
      _loadingMore = false;
      _cursor = null;
      _error = null;
    });
    try {
      final api = session.api;
      if (api == null) return;
      if (pullSync) await session.syncNow();
      if (!mounted || generation != _generation || session.api != api) return;
      final downloads = await session.offlineBooks();
      final collections = _showCollections
          ? session.collections()
          : <String, List<Book>>{};
      Json? home;
      Json? shelf;
      try {
        if (_showCollections) {
          home = await api.home();
        } else {
          final responses = await Future.wait([
            api.home(),
            api.books(status: _status, sort: _sort, query: _query),
          ]);
          home = responses[0];
          shelf = responses[1];
        }
      } on AppError catch (error) {
        if (!error.unreachable) rethrow;
      }
      if (!mounted || generation != _generation) return;
      _offline = home == null;
      _collections = collections;
      final fromHome = home?['continueReading'] as Json?;
      final serverBook = fromHome == null
          ? null
          : session.withLocalState(Book(fromHome['book'] as Json));
      final candidates =
          [...downloads, ?serverBook]
              .where((book) => book.opened > 0 && book.status != 'finished')
              .toList()
            ..sort((a, b) => b.opened.compareTo(a.opened));
      _continue = candidates.firstOrNull;
      _continueMeta = _describeContinue(_continue, fromHome, serverBook);
      // A downloaded book's cached details can be older than the server's (for
      // example contents positions): refresh this one in the background.
      if (_continue case final Book book
          when home != null && session.downloaded(book)) {
        unawaited(
          session
              .detail(book)
              .then((fresh) {
                if (!mounted ||
                    generation != _generation ||
                    _continue?.id != fresh.id) {
                  return;
                }
                setState(() {
                  _continue = fresh;
                  _continueMeta = _describeContinue(
                    fresh,
                    fromHome,
                    serverBook,
                  );
                });
              })
              .catchError((Object _) {}),
        );
      }

      if (_showCollections) {
        final members = collections[_collection] ?? [];
        _books = _sortLocal(
          members
              .where((book) => !_offline || session.downloaded(book))
              .map(session.withLocalState),
        );
      } else if (shelf != null) {
        _cursor = shelf['nextCursor'] as String?;
        _books = _fromShelf(shelf);
      } else {
        _books = _sortLocal(
          downloads.where((book) {
            final query = _query.toLowerCase();
            return (_status == null || book.status == _status) &&
                (query.isEmpty ||
                    '${book.title} ${book.author}'.toLowerCase().contains(
                      query,
                    ));
          }),
        );
      }
    } catch (error) {
      if (!mounted || generation != _generation) return;
      _error = errorMessage(error, 'Could not load your library.');
    } finally {
      if (mounted && generation == _generation) {
        setState(() => _loading = false);
      }
    }
  }

  List<Book> _fromShelf(Json response) => (response['items'] as List? ?? [])
      .cast<Json>()
      .map(Book.new)
      .map(session.withLocalState)
      .where((book) => _status == null || book.status == _status)
      .toList();

  List<Book> _sortLocal(Iterable<Book> books) => books.toList()
    ..sort((a, b) {
      int byTitle() => a.title.toLowerCase().compareTo(b.title.toLowerCase());
      final first = switch (_sort) {
        'title' => byTitle(),
        'author' => a.author.toLowerCase().compareTo(b.author.toLowerCase()),
        'progress' => b.progress.compareTo(a.progress),
        _ => b.opened.compareTo(a.opened),
      };
      return first == 0 ? byTitle() : first;
    });

  void _scrolled() {
    if (_scroll.position.extentAfter < 500 && _error == null) {
      unawaited(_more());
    }
  }

  Future<void> _more() async {
    final cursor = _cursor;
    final api = session.api;
    if (_loading ||
        _loadingMore ||
        cursor == null ||
        cursor.isEmpty ||
        api == null) {
      return;
    }
    final generation = _generation;
    setState(() => _loadingMore = true);
    try {
      final response = await api.books(
        status: _status,
        sort: _sort,
        query: _query,
        cursor: cursor,
      );
      if (!mounted || generation != _generation) return;
      final seen = _books.map((book) => book.id).toSet();
      _books.addAll(_fromShelf(response).where((book) => seen.add(book.id)));
      _cursor = response['nextCursor'] as String?;
    } catch (error) {
      if (mounted && generation == _generation) {
        _error = errorMessage(error, 'Could not load more books.');
      }
    } finally {
      if (mounted && generation == _generation) {
        setState(() => _loadingMore = false);
      }
    }
  }

  void _select(int tab) {
    setState(() {
      _tab = tab;
      _collection = null;
      _searching = false;
    });
    unawaited(session.local.setSetting(session.account, 'libraryTab', '$tab'));
    if (_scroll.hasClients) _scroll.jumpTo(0);
    unawaited(_load());
  }

  Future<void> _open(Widget page) async {
    await Navigator.of(context)
        .push(MaterialPageRoute<void>(builder: (_) => page));
    if (mounted) await _load();
  }

  /// Book Detail: in the pane beside the shelf when there is room, where
  /// tapping the marked cover again closes it; otherwise the full page.
  void _details(Book book, [BuildContext? item]) {
    if (!bookDetailBeside(MediaQuery.sizeOf(context))) {
      unawaited(
        _open(BookPage(session: session, summary: book, offline: _offline)),
      );
      return;
    }
    setState(() => _pane = _pane?.id == book.id ? null : book);
    if (item == null) return;
    // The shelf narrows when the pane opens: keep the cover in view.
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      for (final policy in [
        ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
        ScrollPositionAlignmentPolicy.keepVisibleAtStart,
      ]) {
        if (!item.mounted) return;
        await Scrollable.ensureVisible(
          item,
          alignmentPolicy: policy,
          duration: const Duration(milliseconds: 200),
        );
      }
    });
  }

  /// When the window narrows (a turn to portrait, Split View) with the pane
  /// open, the book carries on as the full page.
  void _paneToPage() {
    final book = _pane;
    if (book == null || !mounted || _route?.isCurrent != true) return;
    if (bookDetailBeside(MediaQuery.sizeOf(context))) return;
    setState(() => _pane = null);
    unawaited(
      _open(BookPage(session: session, summary: book, offline: _offline)),
    );
  }

  Widget _resume(Book book) => FutureBuilder(
    future: session.cover(book),
    builder: (context, snapshot) => ContinueReadingCard(
      title: book.title,
      author: book.author,
      meta: _continueMeta,
      progress: book.progress,
      cover: snapshot.data == null ? null : FileImage(snapshot.data!),
      onTap: () => _open(
        ReaderPage(
          session: session,
          book: book,
          streamComic: book.comic && !_offline && !session.downloaded(book),
        ),
      ),
      onLongPress: () => _details(book),
    ),
  );

  Widget _textResult(Book book) {
    final c = context.colors;
    return Column(
      key: ValueKey(book.id),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        PaperListRow(title: book.title, onTap: () => _details(book)),
        if (book.author.isNotEmpty)
          Text(
            book.author,
            style: PaperText.caption.copyWith(color: c.textSecondary),
          ),
        for (final match in book.textMatches)
          if (match.highlight.isNotEmpty && match.locator.isNotEmpty)
            InkWell(
              onTap: () => _open(
                ReaderPage(
                  session: session,
                  book: book,
                  startAt: match.locator,
                ),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 8,
                  vertical: 10,
                ),
                child: Text.rich(
                  TextSpan(
                    children: [
                      if (book.pdf && locatorPosition(match.locator) != null)
                        TextSpan(
                          text: 'Page ${locatorPosition(match.locator)} · ',
                        ),
                      TextSpan(text: match.before),
                      TextSpan(
                        text: match.highlight,
                        style: const TextStyle(fontWeight: FontWeight.bold),
                      ),
                      TextSpan(text: match.after),
                    ],
                  ),
                  style: PaperText.body.copyWith(color: c.ink),
                ),
              ),
            ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final gutter = pageGutter(context);
    final books = _books;
    final book = _continue;
    final c = context.colors;
    final size = MediaQuery.sizeOf(context);
    final tablet = size.width >= 600;
    final textSearch = _searching && _query.isNotEmpty && !_offline;
    final beside = bookDetailBeside(size);
    final pane = beside ? _pane : null;
    if (_pane != null && !beside) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _paneToPage());
    }
    final shelf = SafeArea(
      right: pane == null,
      child: RefreshIndicator(
        onRefresh: _load,
        child: CustomScrollView(
          controller: _scroll,
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            SliverPadding(
              padding: EdgeInsets.fromLTRB(gutter, 24, gutter, 0),
              sliver: SliverList.list(
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Library',
                          style: Theme.of(context).textTheme.displayLarge,
                        ),
                      ),
                      CircleIconButton(
                        icon: _searching ? Icons.close : Icons.search,
                        tooltip: _searching ? 'Close search' : 'Search library',
                        onPressed: () {
                          setState(() => _searching = !_searching);
                          if (!_searching) {
                            _search.clear();
                            _debounce?.cancel();
                            unawaited(_load());
                          }
                        },
                      ),
                      const SizedBox(width: 12),
                      CircleIconButton(
                        icon: Icons.sticky_note_2_outlined,
                        tooltip: 'Notes from every book',
                        onPressed: () => _open(AllNotesPage(session: session)),
                      ),
                      const SizedBox(width: 12),
                      IconButton(
                        tooltip: 'Settings',
                        padding: EdgeInsets.zero,
                        onPressed: () => _open(SettingsPage(session: session)),
                        icon: Avatar(
                          initial: (session.username ?? '?').characters.first
                              .toUpperCase(),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 22),
                  if (_searching)
                    TextField(
                      controller: _search,
                      autofocus: true,
                      decoration: const InputDecoration(
                        labelText: 'Search library',
                        hintText: 'Title, author, series or book text',
                        prefixIcon: Icon(Icons.search),
                      ),
                      onChanged: (_) {
                        _debounce?.cancel();
                        _debounce = Timer(
                          const Duration(milliseconds: 300),
                          _load,
                        );
                      },
                    )
                  else
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: PaperTabs(
                        labels: _labels,
                        selected: _tab,
                        onSelected: _select,
                      ),
                    ),
                  if (_offline) ...[
                    const SizedBox(height: 16),
                    InlineError(
                      message: 'Offline · Showing downloaded books',
                      onRetry: _load,
                    ),
                  ],
                  if (book != null && !_searching) ...[
                    const SizedBox(height: 24),
                    _resume(book),
                  ],
                  const SizedBox(height: 24),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          _searching
                              ? 'Search results'
                              : _showCollections
                              ? (_collection ?? 'Your collections')
                              : 'On your shelf',
                          style: Theme.of(context).textTheme.titleLarge,
                        ),
                      ),
                      if (!textSearch)
                        Semantics(
                          label: 'Cover size',
                          child: _coverSize(tablet),
                        ),
                      if (_tab >= 0 && !_searching)
                        TextButton(
                          onPressed: () => _select(-1),
                          child: const Text('All books'),
                        ),
                      if (!_showCollections || _collection != null)
                        PopupMenuButton<String>(
                          tooltip: 'Sort shelf',
                          onSelected: (sort) {
                            setState(() => _sort = sort);
                            unawaited(
                              session.local.setSetting(
                                session.account,
                                'librarySort',
                                sort,
                              ),
                            );
                            unawaited(_load());
                          },
                          itemBuilder: (context) => [
                            for (final entry in _sorts.entries)
                              PopupMenuItem(
                                value: entry.key,
                                child: Text(entry.value),
                              ),
                          ],
                          child: Padding(
                            padding: const EdgeInsets.all(8),
                            child: Text(
                              '${_sorts[_sort]} ▾',
                              style: PaperText.body.copyWith(
                                color: c.textSecondary,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  if (_loading) const LinearProgressIndicator(),
                  if (_error != null)
                    InlineError(
                      message: _error!,
                      onRetry: _cursor?.isNotEmpty == true ? _more : _load,
                    ),
                  if (_showCollections && _collection == null)
                    for (final name in _collections.keys)
                      PaperListRow(
                        title: name,
                        trailing: '${_collections[name]!.length}',
                        onTap: () {
                          setState(() => _collection = name);
                          unawaited(_load());
                        },
                      ),
                  if (_showCollections && _collection != null)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton(
                        onPressed: () {
                          setState(() => _collection = null);
                          unawaited(_load());
                        },
                        child: const Text('All collections'),
                      ),
                    ),
                  if (!_loading && _error == null && books.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 16),
                      child: Text(
                        _searching
                            ? 'No books match your search.'
                            : _showCollections && _collection == null
                            ? (_collections.isEmpty
                                  ? 'Add books to a collection from Book Detail.'
                                  : '')
                            : _offline
                            ? 'No downloaded books on this shelf.'
                            : switch (_tab) {
                                0 =>
                                  'Books you start reading will appear here.',
                                1 =>
                                  'Mark a book as Want to read to add it here.',
                                2 => 'Mark a book as Finished to add it here.',
                                _ => 'There are no books on this shelf yet.',
                              },
                      ),
                    ),
                ],
              ),
            ),
            if (!_loading && textSearch)
              SliverPadding(
                padding: EdgeInsets.fromLTRB(gutter, 0, gutter, 28),
                sliver: SliverList.builder(
                  itemCount: books.length,
                  itemBuilder: (context, index) => _textResult(books[index]),
                ),
              )
            else if (!_loading)
              SliverPadding(
                padding: EdgeInsets.fromLTRB(gutter, 0, gutter, 28),
                sliver: SliverGrid.builder(
                  itemCount: books.length,
                  gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                    // As many columns as the chosen cover width allows.
                    maxCrossAxisExtent: _coverWidths[tablet]!,
                    crossAxisSpacing: tablet ? 22 : 14,
                    mainAxisSpacing: 16,
                    childAspectRatio: 0.64,
                  ),
                  itemBuilder: (context, index) {
                    final book = session.withLocalState(books[index]);
                    final marked = pane?.id == book.id;
                    return Semantics(
                      key: ValueKey(book.id),
                      selected: pane == null ? null : marked,
                      // The builder's context is the grid's: the cover needs
                      // its own to be kept in view.
                      child: Builder(
                        builder: (cover) => InkWell(
                          onTap: () => _details(book, cover),
                          child: Column(
                            children: [
                              Stack(
                                children: [
                                  BookArt(book: book, session: session),
                                  if (session.downloaded(book))
                                    Positioned(
                                      right: 6,
                                      bottom: 6,
                                      child: Tooltip(
                                        message: 'Downloaded',
                                        child: CircleAvatar(
                                          radius: 11,
                                          backgroundColor: c.surface,
                                          foregroundColor: c.ink,
                                          child: const Icon(
                                            Icons.download_done,
                                            size: 14,
                                          ),
                                        ),
                                      ),
                                    ),
                                  if (marked)
                                    Positioned.fill(
                                      child: IgnorePointer(
                                        child: DecoratedBox(
                                          decoration: BoxDecoration(
                                            border: Border.all(
                                              color: c.accent,
                                              width: 3,
                                            ),
                                            borderRadius: PaperRadius.coverGrid,
                                          ),
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                              const SizedBox(height: 4),
                              if (book.progress > 0 &&
                                  book.status != 'finished')
                                PaperProgressBar(
                                  value: book.progress,
                                  height: 3,
                                  trackColor: c.line,
                                ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            if (_loadingMore)
              const SliverToBoxAdapter(
                child: Center(child: CircularProgressIndicator()),
              ),
          ],
        ),
      ),
    );
    return PopScope(
      // Back closes the pane before it leaves the library.
      canPop: pane == null,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) setState(() => _pane = null);
      },
      child: Scaffold(
        // Always a row, so the shelf keeps its scroll position (and the tapped
        // cover) as the pane opens beside it.
        body: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(child: shelf),
            if (pane != null)
              Container(
                width: bookDetailPaneWidth(size.width),
                decoration: BoxDecoration(
                  border: BorderDirectional(start: BorderSide(color: c.line)),
                ),
                child: BookPage(
                  key: ValueKey(pane.id),
                  session: session,
                  summary: pane,
                  offline: _offline,
                  onClose: () => setState(() => _pane = null),
                  onChanged: () =>
                      unawaited(_load(pullSync: false, showLoading: false)),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
