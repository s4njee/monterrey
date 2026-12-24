import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import '../data/api.dart';
import '../data/decades.dart';
import '../data/device_library.dart';
import '../data/filters.dart';
import '../data/keep_ready.dart';
import '../data/frame_log.dart';
import '../data/models.dart';
import '../data/personal.dart';
import '../data/series.dart';
import '../data/session.dart';
import '../theme/paper_theme.dart';
import '../ui/continue_reading_card.dart';
import '../ui/decade_row.dart';
import '../ui/paper_widgets.dart';
import 'all_notes_page.dart';
import 'book_page.dart';
import 'book_actions.dart';
import 'browse_page.dart';
import 'catalogs_page.dart';
import 'choose_books.dart';
import 'common.dart';
import 'device_shelf.dart';
import 'download_widgets.dart';
import 'filter_sheet.dart';
import 'home_shelves.dart';
import 'lists_page.dart';
import 'manga_page.dart';
import 'look_back.dart';
import 'private_page.dart';
import 'reader_page.dart';
import 'series_page.dart';
import 'settings_page.dart';
import 'shelf_items.dart';
import 'stats_page.dart';

/// Book Detail opens beside the shelf, not over it, in landscape at 1000
/// points wide and over (TAB-10). Portrait and phones keep the full page.
bool bookDetailBeside(Size size) =>
    size.width >= 1000 && size.width > size.height;

/// The Book Detail pane's width beside the shelf.
double bookDetailPaneWidth(double width) => (width * 0.42).clamp(420, 560);

/// The library: its home page and shelves, or with [choice] one listing opened
/// over it, such as everything by an author or a saved filter.
class LibraryPage extends StatefulWidget {
  const LibraryPage({
    super.key,
    required this.session,
    this.choice,
    this.device,
  });
  final Session session;

  /// The books opened on this device without a server (B11.3).
  final DeviceLibrary? device;
  final ShelfChoice? choice;

  @override
  State<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends State<LibraryPage> {
  static const _labels = [
    'Home',
    'All',
    'Reading',
    'Want to read',
    'Finished',
    'Collections',
  ];

  /// The tabs count from -2: Home, then every book, then [_statuses].
  static const _homeTab = -2;
  static const _allTab = -1;
  static const _statuses = ['reading', 'want', 'finished'];
  static const _sorts = {
    'recent': 'Recent',
    'added': 'Recently added',
    'title': 'Title',
    'author': 'Author',
    'progress': 'Progress',
  };

  final _scroll = ScrollController();
  final _search = TextEditingController();
  Timer? _debounce;
  int _generation = 0;
  ModalRoute<dynamic>? _route;
  int _tab = _homeTab;
  String _sort = 'recent';

  /// Filters that combine (B10.5), and a status that has no tab: not started,
  /// stopped, or any in an opened listing.
  BookFilters _filters = const BookFilters();
  String _moreStatus = '';

  /// How this library's shelf looks, and whether an opened listing shows
  /// series whatever its library does.
  ShelfView _view = const ShelfView();
  bool? _viewSeries;

  /// The series on the shelf when it shows them, else null.
  List<SeriesSummary>? _series;

  /// How many books here are in no series, which a shelf of series leaves out.
  int _others = 0;

  /// The home page's shelves; null when it isn't on show, or the server can't
  /// be asked for them and every book is shown instead.
  List<HomeShelf>? _shelves;

  /// The books chosen, while choosing (B10.7).
  Map<String, Book>? _chosen;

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

  /// The server's libraries, kept for offline use, and the one the shelf
  /// shows; null for all of them.
  List<LibrarySummary> _libraries = [];
  int? _library;

  /// The decades of the comics here, and the one shown (B9.2). A search starts
  /// from every decade and forgets its own when it closes (B9.3).
  Decades _decades = Decades.none;
  DecadeChoice _shelfDecade = everyDecade;
  DecadeChoice _searchDecade = everyDecade;
  bool _bySeries = false;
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
    session.syncsDone.addListener(_syncChanged);
    session.downloads.addListener(_downloadsChanged);
    session.private.addListener(_privateChanged);
    unawaited(_initialize());
  }

  Future<void> _initialize() async {
    try {
      final choice = widget.choice;
      if (choice != null) {
        _tab = _allTab;
        _filters = choice.filters;
        _moreStatus = choice.status;
        _library = choice.library;
        if (_sorts.containsKey(choice.sort)) _sort = choice.sort!;
        _viewSeries = choice.series;
        if (isDecade(choice.decade)) {
          _shelfDecade = (decade: choice.decade, year: choice.year);
          _bySeries = choice.sort == 'grouped';
        }
      } else {
        await _restore();
      }
      _view = await ShelfView.load(session, _library);
      _libraries = await session.savedLibraries();
      for (final tablet in [true, false]) {
        final (lo, hi, _) = tablet ? _coverTablet : _coverPhone;
        final saved = double.tryParse(
          await session.local.setting(session.account, _coverKey(tablet)) ?? '',
        );
        if (saved != null) _coverWidths[tablet] = saved.clamp(lo, hi);
      }
      await _showSaved();
    } catch (_) {
      // Preferences can be retried when the shelf is refreshed.
    }
    if (!mounted) return;
    if (!_opened) unawaited(_reopen().catchError((Object _) {}));
    // Locked or marked on another device: the shelf is asked for again.
    unawaited(session.private.refresh());
    await _load(showLoading: _loading);
  }

  /// The book that was open when the system closed the app (B16.6).
  Future<void> _reopen() async {
    final left = await session.takeOpen();
    if (left == null || !mounted || _route?.isCurrent != true) return;
    await _open(
      ReaderPage(
        session: session,
        book: left.book,
        order: left.order,
        streamComic: left.stream && !session.downloaded(left.book),
      ),
    );
  }

  /// Which shelf this is, among those kept on this device so that each shows at
  /// once and the answer from the server changes it in place (B16.3).
  String get _shelfKey => jsonEncode([
    _wantsHome,
    _showSeries,
    _listing(_filters, _status ?? '', sort: _order),
  ]);

  bool get _savesShelf => !_searching && !_showCollections;

  /// Shows a shelf chosen here: as it was last seen, while the server is asked.
  Future<void> _show() async {
    final generation = ++_generation;
    if (_savesShelf) {
      if (session.listings.now(_shelfKey) case final saved?) {
        setState(() => _fill(saved));
      } else {
        setState(() => _loading = true);
        try {
          final saved = await session.listings.find(_shelfKey);
          if (!mounted || generation != _generation) return;
          if (saved != null) setState(() => _fill(saved));
        } catch (_) {
          // The server's answer will do.
        }
        if (!mounted || generation != _generation) return;
      }
      return _load(showLoading: _loading);
    }
    if (_showCollections) {
      // Kept here already: only their order comes from the server.
      setState(() {
        _shelves = null;
        _series = null;
        _cursor = null;
        _collections = session.collections();
        _books = _collected();
        _decades = Decades.none;
        _loading = false;
        _error = null;
      });
      return _load(showLoading: false);
    }
    return _load();
  }

  /// The shelf as it was left, when the app starts.
  Future<void> _showSaved() async {
    if (!_savesShelf) return;
    final (saved, downloads) = await (
      session.listings.find(_shelfKey),
      session.offlineBooks(),
    ).wait;
    if (!mounted || saved == null) return;
    setState(() {
      _fill(saved);
      _resumeFrom(saved['home'] as Json?, downloads);
    });
  }

  void _fill(Json saved) {
    final shelf = saved['shelf'] as Json?;
    _shelves = switch (saved['shelves']) {
      final List shelves => [
        for (final s in shelves.cast<Json>()) HomeShelf(s),
      ],
      _ => null,
    };
    _cursor = shelf?['nextCursor'] as String?;
    _series = !_showSeries ? null : [if (shelf != null) ..._seriesFrom(shelf)];
    _others = shelf?['others'] as int? ?? 0;
    _books = _showSeries || shelf == null ? [] : _fromShelf(shelf);
    _decades = switch (saved['decades']) {
      final Json decades => Decades.fromJson(decades),
      _ => Decades.none,
    };
    _loading = false;
    _loadingMore = false;
    _error = null;
  }

  void _saveShelf(Json home, List<HomeShelf>? shelves, Json? shelf) {
    if (!_savesShelf) return;
    session.listings.save(_shelfKey, {
      'home': home,
      'shelves': ?shelves?.map((s) => s.json).toList(),
      'shelf': ?shelf,
      'decades': _decades.json,
    });
  }

  /// The book on the Continue card: the last one opened that isn't finished,
  /// here or by the server's account. Returns the server's.
  Book? _resumeFrom(Json? home, List<Book> downloads) {
    final fromHome = home?['continueReading'] as Json?;
    final serverBook = fromHome == null
        ? null
        : session.withLocalState(Book(fromHome['book'] as Json));
    _continue = _lastOpened([...downloads, ?serverBook]);
    _continueMeta = _describeContinue(_continue, fromHome, serverBook);
    return serverBook;
  }

  static Book? _lastOpened(Iterable<Book> books) =>
      (books
              .where((book) => book.opened > 0 && book.status != 'finished')
              .toList()
            ..sort((a, b) => b.opened.compareTo(a.opened)))
          .firstOrNull;

  /// Back from a book: its place shows at once, by what's known here, while
  /// the shelf is asked for again.
  void _showRead() => setState(() {
    final before = _continue;
    final now = _lastOpened(
      [
        // First, as it knows the book's contents.
        ?before,
        ..._books,
        for (final shelf in _shelves ?? const <HomeShelf>[]) ...shelf.books,
      ].map(session.withLocalState),
    );
    if (now == null) return;
    _continue = now;
    _continueMeta = _describeContinue(now, null, null);
  });

  /// The shelf as it was left.
  Future<void> _restore() async {
    final local = session.local;
    final account = session.account;
    _tab =
        (int.tryParse(await local.setting(account, 'libraryTab') ?? '') ??
                _homeTab)
            .clamp(_homeTab, 3);
    final sort = await local.setting(account, 'librarySort');
    if (_sorts.containsKey(sort)) _sort = sort!;
    _library = int.tryParse(await local.setting(account, 'library') ?? '');
    if (_library != null && _tab == _homeTab) _tab = _allTab;
    _shelfDecade = await _savedDecade(_library);
    _bySeries = await local.setting(account, 'decadeOrder') == 'series';
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
  }

  static String _coverKey(bool tablet) =>
      tablet ? 'coverWidth.tablet' : 'coverWidth.phone';

  /// Small book, slider, large book: the shelf's cover size.
  Widget _coverSize(bool tablet, [VoidCallback? changed]) {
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
            onChanged: (v) {
              setState(() => _coverWidths[tablet] = v);
              changed?.call();
            },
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
    session.syncsDone.removeListener(_syncChanged);
    session.downloads.removeListener(_downloadsChanged);
    session.private.removeListener(_privateChanged);
    _debounce?.cancel();
    _scroll.dispose();
    _search.dispose();
    super.dispose();
  }

  bool get _opened => widget.choice != null;

  String? get _status => _tab >= 0 && _tab < _statuses.length && !_searching
      ? _statuses[_tab]
      : _moreStatus.isEmpty
      ? null
      : _moreStatus;
  bool get _showCollections => _tab == 3 && !_searching;
  String get _query =>
      _searching ? _search.text.trim() : widget.choice?.search ?? '';
  bool get _unfiltered => _filters.isEmpty && _moreStatus.isEmpty;

  /// Whether to ask for the home page's shelves, and whether they're on show.
  bool get _wantsHome =>
      _tab == _homeTab && !_searching && _library == null && _unfiltered;
  bool get _atHome => _wantsHome && _shelves != null;

  String? _kindOf(int? library) =>
      _libraries.where((l) => l.id == library).firstOrNull?.kind;

  /// Whether the shelf can show series (a search, a decade and a collection
  /// list books), and whether it does.
  bool get _canShowSeries =>
      !_wantsHome &&
      !_showCollections &&
      _query.isEmpty &&
      _decade.decade.isEmpty;
  bool get _showSeries =>
      _canShowSeries &&
      _chosen == null &&
      (_viewSeries ?? _view.showsSeries(_kindOf(_library)));
  ShelfLayout get _layout => _view.layoutFor(series: _showSeries);

  void _setView(ShelfView view) {
    final before = _showSeries;
    setState(() {
      if (view.series != _view.series) _viewSeries = null;
      _view = view;
    });
    unawaited(view.save(session, _library));
    if (_showSeries != before) unawaited(_show());
  }

  /// What's listed, as a saved filter or the reader's next book asks for it.
  String _listing(BookFilters filters, String status, {String? sort}) =>
      ShelfChoice(
        filters: filters,
        status: status,
        library: _library,
        sort: sort ?? (_sort == 'recent' ? null : _sort),
        search: _query,
        decade: _decade.decade,
        year: _decade.year,
      ).query;

  /// What "Keep the next few ready" keeps from here: an open collection's books,
  /// or an opened shelf's as it's filtered now.
  ReadySource? get _readySource {
    if (_showCollections) {
      final name = _collection;
      return name == null
          ? null
          : ReadySource(ReadyKind.collection, name, name);
    }
    if (!_opened || _searching || _showSeries || _status == 'finished') {
      return null;
    }
    return ReadySource(
      ReadyKind.shelf,
      _listing(_filters, _status ?? ''),
      widget.choice?.title ?? 'A shelf',
    );
  }

  /// The order a book is opened from, for what comes after it (B10.2): a
  /// decade's, else its series.
  String get _readingOrder => _decade.decade.isEmpty || _showCollections
      ? ''
      : _listing(
          _filters,
          '',
          sort: _bySeries && !_searching ? 'grouped' : 'published',
        );

  void _filter(BookFilters filters, String status) {
    setState(() {
      _filters = filters;
      _moreStatus = status;
      if (!_opened) {
        final tab = _statuses.indexOf(status);
        if (tab >= 0) {
          _tab = tab;
          _moreStatus = '';
        } else if (_tab < 3 || status.isNotEmpty) {
          _tab = _allTab;
        }
      }
      _chosen = null;
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
    unawaited(_show());
  }

  /// Whether [book] has the status on show, by what's read on this device.
  bool _hasStatus(Book book) => switch (_status) {
    null => true,
    'unread' => book.status.isEmpty && book.opened == 0 && book.progress == 0,
    final status => book.status == status,
  };

  void _toggle(Book book) => setState(() {
    final chosen = _chosen ??= {};
    if (chosen.remove(book.id) == null) chosen[book.id] = book;
  });

  /// Starts or ends choosing; a shelf of series shows its books meanwhile.
  void _choosing(Map<String, Book>? chosen, {bool reload = false}) {
    final before = _showSeries;
    setState(() => _chosen = chosen);
    if (reload || _showSeries != before) {
      unawaited(_showSeries != before ? _show() : _load(showLoading: false));
    }
  }

  /// Whether [book] belongs on the shelf for the chosen library. A download
  /// from before libraries were recorded stays on every shelf.
  bool _inLibrary(Book book) =>
      _library == null || book.libraryId == 0 || book.libraryId == _library;

  /// The libraries, fetched alongside the shelf; a failure keeps the saved list.
  Future<void> _refreshLibraries(MonterreyApi api) async {
    try {
      final libraries = await api.libraries();
      if (!mounted) return;
      setState(() => _libraries = libraries);
      await session.local.setSetting(
        session.account,
        'libraries',
        jsonEncode([for (final l in libraries) l.toJson()]),
      );
    } catch (_) {
      // Offline or an older server: the saved list stands.
    }
  }

  static String _decadeKey(int? library) => 'decade.${library ?? 'all'}';

  /// The decade last shown in [library].
  Future<DecadeChoice> _savedDecade(int? library) async {
    final saved =
        await session.local.setting(session.account, _decadeKey(library)) ?? '';
    return (decade: isDecade(saved) ? saved : '', year: null);
  }

  /// The decade chosen where the reader is: the shelf, or the search.
  DecadeChoice get _decade => _showCollections
      ? everyDecade
      : _searching
      ? _searchDecade
      : _shelfDecade;

  bool get _grouped =>
      _bySeries && !_searching && int.tryParse(_decade.decade) != null;

  /// The server's name for the order on show.
  String get _order => switch (_decade.decade) {
    '' => _sort,
    'undated' => 'title',
    _ => _grouped ? 'grouped' : 'published',
  };

  void _chooseDecade(DecadeChoice choice) {
    setState(() {
      if (_searching) {
        _searchDecade = choice;
      } else {
        _shelfDecade = choice;
      }
    });
    if (!_searching && !_opened) {
      unawaited(
        session.local.setSetting(
          session.account,
          _decadeKey(_library),
          choice.decade,
        ),
      );
    }
    unawaited(_show());
  }

  void _chooseOrder(bool bySeries) {
    setState(() => _bySeries = bySeries);
    unawaited(
      session.local.setSetting(
        session.account,
        'decadeOrder',
        bySeries ? 'series' : 'published',
      ),
    );
    unawaited(_show());
  }

  Future<void> _chooseLibrary(int? id) async {
    final decade = await _savedDecade(id);
    final view = await ShelfView.load(session, id);
    if (!mounted) return;
    setState(() {
      _library = id;
      _view = view;
      if (id != null && _tab == _homeTab) _tab = _allTab;
      _chosen = null;
      _collection = null;
      _shelfDecade = decade;
      _decades = Decades.none;
    });
    unawaited(
      session.local.setSetting(
        session.account,
        'library',
        id?.toString() ?? '',
      ),
    );
    if (_scroll.hasClients) _scroll.jumpTo(0);
    unawaited(_show());
  }

  /// A download started from the pane beside the shelf finishes while the
  /// shelf is on screen: show its badge.
  void _downloadsChanged() {
    if (mounted && _pane != null) setState(() {});
  }

  /// What may be listed changed: the shelf, and a book beside it, go at once.
  void _privateChanged() {
    if (!mounted) return;
    setState(() {
      if (_pane case final pane? when session.private.hides(pane)) _pane = null;
      _chosen = null;
      _books = [];
      _shelves = null;
      _series = null;
      _continue = null;
      _collections = {};
      _libraries = [
        for (final library in _libraries)
          if (!session.private.hidesLibrary(library.id)) library,
      ];
      if (_library case final library?
          when session.private.hidesLibrary(library)) {
        _library = null;
      }
    });
    unawaited(_show());
  }

  /// A change here, and a sync that ends just after it, ask for the shelf once.
  bool _asking = false;

  /// A sync ended while the shelf was still being asked for.
  bool _again = false;

  void _syncChanged() {
    if (_asking) return;
    _asking = true;
    Timer.run(() {
      _asking = false;
      if (!mounted || _route?.isCurrent != true) return;
      if (_loading) {
        _again = true;
      } else {
        unawaited(_load(showLoading: false));
      }
    });
  }

  /// Asked for by hand: what other devices sent comes first. What's on the
  /// shelf stays meanwhile.
  Future<void> _refresh() async {
    await (session.syncNow(), session.private.refresh()).wait;
    if (mounted) await _load(showLoading: false);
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

  /// Asks the server for the shelf. It never waits for a sync: one that brings
  /// a change asks again (B16.3).
  Future<void> _load({bool showLoading = true}) async {
    final generation = ++_generation;
    // A refresh nobody asked for keeps the pages already loaded, so a shelf
    // scrolled a long way down stays where it is.
    final keep = !showLoading && !_loading;
    setState(() {
      _loading = showLoading;
      _loadingMore = false;
      if (!keep) _cursor = null;
      _error = null;
    });
    final shownSeries = _series ?? const <SeriesSummary>[];
    try {
      final api = session.api;
      if (api == null) return;
      await session.private.agree();
      if (!mounted || generation != _generation || session.api != api) return;
      if (_showCollections) await session.refreshCollectionOrder();
      final downloads = await session.offlineBooks();
      final collections = _showCollections
          ? session.collections()
          : <String, List<Book>>{};
      Json? home;
      Json? shelf;
      List<HomeShelf>? shelves;
      final asSeries = _showSeries;
      var decades = Decades.none;
      unawaited(_refreshLibraries(api));
      try {
        if (_wantsHome) {
          final asked = api
              .homeShelves()
              // An older server has none to give: every book, as before.
              .then<List<HomeShelf>?>((shelves) => shelves)
              .catchError(
                (Object _) => null,
                test: (error) => error is AppError && !error.unreachable,
              );
          final (summary, found) = await (api.home(), asked).wait;
          home = summary;
          shelves = found;
        }
        if (_showCollections) {
          home = await api.home();
        } else if (shelves == null) {
          final counts = api
              .decades(
                status: _status,
                query: _query,
                library: _library,
                filters: _filters,
              )
              // An older server has none to give.
              .catchError((Object _) => Decades.none);
          final responses = await Future.wait([api.home(), _page(api)]);
          home = responses[0];
          shelf = responses[1];
          decades = await counts;
          if (!mounted || generation != _generation) return;
          if (decades.isEmpty && _decade.decade.isNotEmpty) {
            // The decade kept for this library has gone with its comics.
            _shelfDecade = _searchDecade = everyDecade;
            shelf = await _page(api);
          }
        }
      } on ParallelWaitError<dynamic, dynamic> catch (error) {
        final (home, shelves) = error.errors as (AsyncError?, AsyncError?);
        final cause = (home ?? shelves)!.error;
        if (cause is! AppError || !cause.unreachable) {
          Error.throwWithStackTrace(
            cause,
            error.stackTrace ?? StackTrace.empty,
          );
        }
      } on AppError catch (error) {
        if (!error.unreachable) rethrow;
      }
      if (!mounted || generation != _generation) return;
      _offline = home == null;
      _shelves = shelves;
      _series = asSeries ? [] : null;
      _collections = collections;
      final fromHome = home?['continueReading'] as Json?;
      final serverBook = _resumeFrom(home, downloads);
      session.continueReading.value = _continue;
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
        _books = _collected();
      } else if (shelf != null) {
        final next = shelf['nextCursor'] as String?;
        final page = asSeries ? const <Book>[] : _fromShelf(shelf);
        if (asSeries) {
          final series = _seriesFrom(shelf);
          _others = shelf['others'] as int? ?? 0;
          _books = [];
          // A refresh keeps the series already scrolled past.
          final loaded = keep ? shownSeries : const <SeriesSummary>[];
          if (loaded.length > series.length && next != null) {
            final first = {for (final s in series) s.id};
            _series = [
              ...series,
              ...loaded.where((s) => !first.contains(s.id)),
            ];
          } else {
            _cursor = next;
            _series = series;
          }
        } else if (keep && _books.length > page.length && next != null) {
          final first = page.map((book) => book.id).toSet();
          _books = [
            ...page,
            ..._books
                .where((book) => !first.contains(book.id))
                .map(session.withLocalState)
                .where(_hasStatus),
          ];
        } else {
          _cursor = next;
          _books = page;
        }
      } else if (shelves != null) {
        _books = [];
      } else {
        final here = downloads.where((book) {
          final query = _query.toLowerCase();
          return _inLibrary(book) &&
              _hasStatus(book) &&
              _filters.matches(
                book,
                kind: _kindOf(book.libraryId) ?? '',
                rating: session.review(book.id).rating,
              ) &&
              (query.isEmpty ||
                  '${book.title} ${book.author}'.toLowerCase().contains(query));
        }).toList();
        decades = Decades.of(here);
        _books = _sortLocal(here.where((book) => inDecade(book, _decade)));
        if (asSeries) {
          _series = _localSeries(_books);
          _others = _books.where((book) => book.seriesId.isEmpty).length;
          _books = [];
        }
      }
      _decades = decades;
      if (home != null) _saveShelf(home, shelves, shelf);
    } catch (error) {
      if (!mounted || generation != _generation) return;
      _error = errorMessage(error, 'Could not load your library.');
    } finally {
      if (mounted && generation == _generation) {
        setState(() => _loading = false);
        if (_again) {
          _again = false;
          unawaited(_load(showLoading: false));
        } else if (keep) {
          _continueLoading();
        }
      }
    }
  }

  /// The books of the collection that's open.
  List<Book> _collected() => _sortLocal(
    (_collections[_collection] ?? const <Book>[])
        .where((book) => !_offline || session.downloaded(book))
        .where(_inLibrary)
        .map(session.withLocalState),
  );

  List<Book> _fromShelf(Json response) => (response['items'] as List? ?? [])
      .cast<Json>()
      .map(Book.new)
      .map(session.withLocalState)
      .where(_hasStatus)
      .toList();

  List<SeriesSummary> _seriesFrom(Json response) => [
    for (final series in (response['items'] as List? ?? []).cast<Json>())
      SeriesSummary(series),
  ];

  /// The downloaded books' series, for reading offline.
  List<SeriesSummary> _localSeries(List<Book> books) {
    final groups = <String, List<Book>>{};
    for (final book in books) {
      if (book.seriesId.isEmpty) continue;
      (groups[book.seriesId] ??= []).add(book);
    }
    return [
      for (final group in groups.values)
        () {
          final library = _libraries
              .where((l) => l.id == group.first.libraryId)
              .firstOrNull;
          return seriesFrom(group, library?.name ?? '', library?.kind ?? '');
        }(),
    ];
  }

  /// A page of what the shelf shows, from the server.
  Future<Json> _page(MonterreyApi api, {String? cursor}) =>
      (_showSeries ? api.series : api.books)(
        status: _status,
        sort: _order,
        query: _query,
        cursor: cursor,
        library: _library,
        decade: _decade.decade,
        year: _decade.year,
        filters: _filters,
      );

  List<Book> _sortLocal(Iterable<Book> books) => books.toList()
    ..sort((a, b) {
      int byTitle() => a.title.toLowerCase().compareTo(b.title.toLowerCase());
      final first = switch (_order) {
        'published' => byCoverDate(a, b),
        'grouped' => bySeries(a, b),
        'title' => byTitle(),
        'author' => a.author.toLowerCase().compareTo(b.author.toLowerCase()),
        'progress' => b.progress.compareTo(a.progress),
        _ => b.opened.compareTo(a.opened),
      };
      return first == 0 ? byTitle() : first;
    });

  void _scrolled() {
    // Two screens ahead, so a fast scroll doesn't run out.
    if (_scroll.position.extentAfter < _scroll.position.viewportDimension * 2 &&
        _error == null) {
      unawaited(_more());
    }
  }

  /// Loads the next page if a refresh left the reader at the end of this one.
  void _continueLoading() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (mounted && _scroll.hasClients) _scrolled();
  });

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
      final response = await _page(api, cursor: cursor);
      if (!mounted || generation != _generation) return;
      if (_series case final series?) {
        final seen = {for (final s in series) s.id};
        series.addAll(_seriesFrom(response).where((s) => seen.add(s.id)));
      } else {
        final seen = _books.map((book) => book.id).toSet();
        _books.addAll(_fromShelf(response).where((book) => seen.add(book.id)));
      }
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
      _moreStatus = '';
      if (tab == _homeTab) _filters = const BookFilters();
      _chosen = null;
      _collection = null;
      _searching = false;
    });
    if (tab == _homeTab && _library != null) {
      unawaited(
        session.local.setSetting(session.account, 'libraryTab', '$tab'),
      );
      unawaited(_chooseLibrary(null));
      return;
    }
    unawaited(session.local.setSetting(session.account, 'libraryTab', '$tab'));
    if (_scroll.hasClients) _scroll.jumpTo(0);
    unawaited(_show());
  }

  Future<void> _open(Widget page) async {
    final name = page is ReaderPage ? null : '${page.runtimeType}';
    if (name != null) FrameLog.instance.entered(name);
    await Navigator.of(context)
        .push(MaterialPageRoute<void>(builder: (_) => page));
    if (name != null) FrameLog.instance.left(name);
    if (!mounted) return;
    _showRead();
    unawaited(session.private.refresh());
    await _load(showLoading: false);
  }

  /// One-offs are in no series: a shelf of series says so, rather than hide
  /// them.
  void _showOthers() => unawaited(
    openShelf(
      context,
      session,
      ShelfChoice(
        filters: _filters.withValue('series', 'none'),
        status: _status ?? '',
        library: _library,
        title: 'Not in a series',
        series: false,
      ),
    ),
  );

  void _openSeries(SeriesSummary series) =>
      unawaited(_open(SeriesPage(session: session, id: series.id)));

  /// Book Detail: in the pane beside the shelf when there is room, where
  /// tapping the marked cover again closes it; otherwise the full page.
  void _details(Book book, [BuildContext? item]) {
    if (!bookDetailBeside(MediaQuery.sizeOf(context))) {
      unawaited(
        _open(
          BookPage(
            session: session,
            summary: book,
            offline: _offline,
            order: _readingOrder,
          ),
        ),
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
      _open(
        BookPage(
          session: session,
          summary: book,
          offline: _offline,
          order: _readingOrder,
        ),
      ),
    );
  }

  /// Renames, deletes or moves a collection (B10.7).
  Future<void> _changeCollection(String name, String action) async {
    final names = [..._collections.keys];
    final at = names.indexOf(name);
    try {
      switch (action) {
        case 'rename':
          final to = await askText(
            context,
            'Rename collection',
            'Name',
            initial: name,
            maxLength: 80,
          );
          if (to == null || to == name || !mounted) return;
          if (names.contains(to) &&
              !await confirm(
                context,
                'Combine with “$to”?',
                'There’s already a collection called $to. Its books and those '
                    'in $name become one collection.',
                'Combine',
              )) {
            return;
          }
          await session.renameCollection(name, to);
          if (_collection == name) _collection = to;
        case 'delete':
          if (!await confirm(
            context,
            'Delete “$name”?',
            'Its books stay in the library.',
            'Delete',
          )) {
            return;
          }
          await session.deleteCollection(name);
          if (_collection == name) _collection = null;
        case 'up':
          await session.orderCollections(movedItem(names, at, at - 1));
        case 'down':
          await session.orderCollections(movedItem(names, at, at + 1));
      }
      if (mounted) await _show();
    } catch (error) {
      if (mounted) {
        say(context, errorMessage(error, 'Could not change this collection.'));
      }
    }
  }

  Widget _collectionMenu(String name) {
    final names = [..._collections.keys];
    final at = names.indexOf(name);
    return PopupMenuButton<String>(
      tooltip: 'Actions for $name',
      onSelected: (action) => unawaited(_changeCollection(name, action)),
      itemBuilder: (_) => [
        const PopupMenuItem(value: 'rename', child: Text('Rename…')),
        if (_collection == null && at > 0)
          const PopupMenuItem(value: 'up', child: Text('Move up')),
        if (_collection == null && at < names.length - 1)
          const PopupMenuItem(value: 'down', child: Text('Move down')),
        const PopupMenuItem(value: 'delete', child: Text('Delete…')),
      ],
    );
  }

  Future<void> _chooseFilters() => showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (_) => FilterSheet(
      session: session,
      filters: _filters,
      status: _status ?? '',
      query: _listing,
      series: _showSeries,
      onChange: _filter,
      onOpen: (saved) => unawaited(
        openShelf(
          context,
          session,
          ShelfChoice.fromQuery(
            saved.query,
            title: saved.name,
            series: saved.series,
          ),
        ),
      ),
    ),
  );

  /// Series or books, the layout, and on a phone the size of the covers
  /// (B10.13).
  Future<void> _chooseView(bool tablet) => showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (context) => StatefulBuilder(
      builder: (context, rebuild) {
        void set(VoidCallback change) {
          change();
          rebuild(() {});
        }

        Widget choice<T extends Object>(
          String label,
          Map<T, String> options,
          T value,
          ValueChanged<T> choose,
        ) => Padding(
          padding: const EdgeInsets.only(bottom: 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label, style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                children: [
                  for (final entry in options.entries)
                    ChoiceChip(
                      showCheckmark: false,
                      label: Text(entry.value),
                      selected: entry.key == value,
                      onSelected: (_) => set(() => choose(entry.key)),
                    ),
                ],
              ),
            ],
          ),
        );
        return SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // As wide as the sheet can be.
                const SizedBox(width: double.infinity),
                if (_canShowSeries && _chosen == null)
                  choice(
                    'Show',
                    const {true: 'Series', false: 'Books'},
                    _showSeries,
                    (series) => _setView(_view.copyWith(series: series)),
                  ),
                choice(
                  'Layout',
                  {for (final l in ShelfLayout.values) l: l.label},
                  _layout,
                  (layout) => _setView(_view.copyWith(layout: layout)),
                ),
                if (!tablet && _layout != ShelfLayout.list) ...[
                  Text(
                    'Cover size',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  _coverSize(tablet, () => rebuild(() {})),
                ],
                TextButton(
                  onPressed: () {
                    Navigator.pop(context);
                    _choosing({}, reload: false);
                  },
                  child: const Text('Choose books…'),
                ),
              ],
            ),
          ),
        );
      },
    ),
  );

  Future<void> _arrange() async {
    final saved = await Navigator.of(context).push(
      MaterialPageRoute<bool>(
        builder: (_) => ArrangeShelves(session: session, shelves: _shelves!),
      ),
    );
    if (saved == true && mounted) await _show();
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
      onSecondaryTapUp: (details) => _menu(book, details.globalPosition),
    ),
  );

  void _menu(Book book, Offset at) => unawaited(
    showBookMenu(context, session, book, at, () {
      if (mounted) unawaited(_show());
    }),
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

  /// "Library", or the chosen library's name; a menu of libraries when there
  /// is more than one.
  Widget _title() {
    final style = Theme.of(context).textTheme.displayLarge;
    final chosen = _libraries.where((l) => l.id == _library).firstOrNull;
    if (_opened) {
      return Text(
        widget.choice!.title ?? chosen?.name ?? 'Library',
        style: style,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      );
    }
    final name = chosen?.name ?? 'Library';
    if (!showLibraryPicker(_libraries, _library)) {
      return Text(name, style: style, overflow: TextOverflow.ellipsis);
    }
    final c = context.colors;
    Widget item(String label, int count, bool selected, [String? cover]) => Row(
      children: [
        SizedBox(
          width: 28,
          child: selected ? Icon(Icons.check, size: 18, color: c.accent) : null,
        ),
        if (cover != null) _LibraryCover(widget.session, cover),
        Expanded(child: Text(label, overflow: TextOverflow.ellipsis)),
        const SizedBox(width: 16),
        Text(
          '$count',
          style: PaperText.caption.copyWith(color: c.textTertiary),
        ),
      ],
    );
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: PopupMenuButton<int>(
        tooltip: 'Choose a library',
        // -1 stands for all libraries: a menu value can't be null.
        onSelected: (id) => unawaited(_chooseLibrary(id < 0 ? null : id)),
        itemBuilder: (context) => [
          PopupMenuItem(
            value: -1,
            child: item(
              'All libraries',
              _libraries.fold(0, (sum, l) => sum + l.books),
              _library == null,
            ),
          ),
          for (final library in _libraries)
            PopupMenuItem(
              value: library.id,
              child: item(
                library.name,
                library.books,
                library.id == _library,
                library.cover,
              ),
            ),
        ],
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Text(name, style: style, overflow: TextOverflow.ellipsis),
            ),
            const SizedBox(width: 4),
            Icon(Icons.expand_more, color: c.textSecondary),
          ],
        ),
      ),
    );
  }

  /// The shelf in a decade, By series: a heading for each, then its issues. Rows
  /// are built as they come into view, however many series there are.
  Widget _seriesShelf(double width, double cover, double spacing, Book? pane) {
    final list = _layout == ShelfLayout.list;
    final cells = shelfCells(width, cover: cover, spacing: spacing);
    final columns = list ? 1 : cells.columns;
    final height = list
        ? null
        : cells.height +
              (_layout == ShelfLayout.titles ? titleHeight(context) : 0);
    final rows = seriesRows(_books, columns);
    return SliverList.builder(
      itemCount: rows.length,
      itemBuilder: (context, index) {
        final (:heading, :start, :count) = rows[index];
        if (heading != null) {
          return Padding(
            padding: EdgeInsets.only(top: index == 0 ? 0 : 12, bottom: 12),
            child: Semantics(
              header: true,
              child: Text(
                heading,
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
          );
        }
        return Padding(
          padding: EdgeInsets.only(bottom: list ? 0 : 16),
          child: SizedBox(
            height: height,
            child: Row(
              spacing: spacing,
              children: [
                for (var i = start; i < start + columns; i++)
                  Expanded(
                    child: i < start + count
                        ? _shelfBook(_books[i], pane)
                        : const SizedBox(),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _shelfBook(Book summary, Book? pane) {
    final book = session.withLocalState(summary);
    return ShelfTile.book(
      session,
      book,
      layout: _layout,
      marked: pane?.id == book.id,
      chosen: _chosen?.containsKey(book.id),
      onTap: (tile) => _chosen == null ? _details(book, tile) : _toggle(book),
      onLongPress: () => _toggle(book),
      onMenu: (at) => _menu(book, at),
    );
  }

  /// The filters on, each taken off with a tap.
  Widget _chips() => Wrap(
    spacing: 8,
    children: [
      if (_moreStatus.isNotEmpty)
        InputChip(
          label: Text(filterStatuses[_moreStatus]!),
          deleteButtonTooltipMessage: 'Remove filter: status',
          onDeleted: () => _filter(_filters, ''),
        ),
      for (final (label, without) in _filters.chips)
        InputChip(
          label: Text(label),
          deleteButtonTooltipMessage: 'Remove filter: $label',
          onDeleted: () => _filter(without, _status ?? ''),
        ),
    ],
  );

  /// Pages about the whole library that have no room of their own up here.
  Widget _moreMenu(bool tablet) => PopupMenuButton<Widget Function()>(
    tooltip: 'More',
    icon: const Icon(Icons.more_horiz),
    onSelected: (page) => unawaited(_open(page())),
    itemBuilder: (_) => [
      for (final (label, page) in <(String, Widget Function())>[
        ('Browse authors, genres and tags', () => BrowsePage(session: session)),
        ('Reading lists', () => ListsPage(session: session)),
        ('Your reading', () => StatsPage(session: session)),
        (
          'Catalogs from other servers',
          () => CatalogsPage(session: session, device: widget.device),
        ),
        if (!tablet)
          ('Notes from every book', () => AllNotesPage(session: session)),
        if (widget.device case final device?)
          (
            'On this device',
            () => DeviceShelfPage(device: device, session: session),
          ),
      ])
        PopupMenuItem(value: page, child: Text(label)),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final gutter = pageGutter(context);
    final books = _books;
    final series = _series;
    final book = _continue;
    final chosen = _chosen;
    final filtersOn = _filters.chips.length + (_moreStatus.isEmpty ? 0 : 1);
    // The names of the collections, rather than the books in one.
    final listing = _showCollections && _collection == null;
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
        onRefresh: _refresh,
        child: CustomScrollView(
          controller: _scroll,
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            SliverPadding(
              padding: EdgeInsets.fromLTRB(gutter, 24, gutter, 0),
              sliver: SliverList.list(
                children: [
                  if (_opened)
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: TextButton.icon(
                        icon: const Icon(Icons.chevron_left, size: 20),
                        onPressed: () => Navigator.of(context).maybePop(),
                        label: const Text('Back'),
                      ),
                    ),
                  if (_opened)
                    _title()
                  else
                    Row(
                      children: [
                        Expanded(child: _title()),
                        CircleIconButton(
                          icon: _searching ? Icons.close : Icons.search,
                          tooltip: _searching
                              ? 'Close search'
                              : 'Search library',
                          onPressed: () {
                            setState(() {
                              _searching = !_searching;
                              _searchDecade = everyDecade;
                            });
                            if (!_searching) {
                              _search.clear();
                              _debounce?.cancel();
                              unawaited(_show());
                            }
                          },
                        ),
                        const SizedBox(width: 12),
                        // A phone's title needs the room: there it's in Settings.
                        if (tablet) ...[
                          CircleIconButton(
                            icon: Icons.explore_outlined,
                            tooltip: 'Manga and comics to read free',
                            onPressed: () => _open(MangaPage(session: session)),
                          ),
                          const SizedBox(width: 12),
                          CircleIconButton(
                            icon: Icons.sticky_note_2_outlined,
                            tooltip: 'Notes from every book',
                            onPressed: () =>
                                _open(AllNotesPage(session: session)),
                          ),
                          const SizedBox(width: 4),
                        ],
                        PrivateLockButton(session: session),
                        _moreMenu(tablet),
                        IconButton(
                          tooltip: 'Settings',
                          padding: EdgeInsets.zero,
                          onPressed: () =>
                              _open(SettingsPage(session: session)),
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
                  else if (!_opened)
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: PaperTabs(
                        labels: _labels,
                        selected: _tab - _homeTab,
                        onSelected: (index) => _select(index + _homeTab),
                      ),
                    ),
                  if (_offline) ...[
                    const SizedBox(height: 16),
                    InlineError(
                      message: 'Offline · Showing downloaded books',
                      onRetry: _load,
                    ),
                  ],
                  if (!_showCollections && !_atHome && !_decades.isEmpty) ...[
                    const SizedBox(height: 14),
                    DecadeRow(
                      decades: _decades,
                      choice: _decade,
                      onChoose: _chooseDecade,
                      bySeries: _searching ? null : _bySeries,
                      onBySeries: _chooseOrder,
                    ),
                  ],
                  if (book != null &&
                      !_searching &&
                      !_opened &&
                      _unfiltered &&
                      _decade.decade.isEmpty) ...[
                    const SizedBox(height: 24),
                    _resume(book),
                  ],
                  if (!_atHome) const SizedBox(height: 24),
                  if (!_atHome)
                    // The tools go under the title when large text needs the room.
                    Wrap(
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Semantics(
                          container: true,
                          header: true,
                          child: Text(
                            _searching
                                ? 'Search results'
                                : _showCollections
                                ? (_collection ?? 'Your collections')
                                : switch (_decade.decade) {
                                    '' when _opened =>
                                      _showSeries ? 'Series' : 'Books',
                                    '' => 'On your shelf',
                                    'undated' => 'Undated comics',
                                    final decade =>
                                      '${_decade.year ?? '${decade}s'} comics',
                                  },
                            style: Theme.of(context).textTheme.titleLarge,
                          ),
                        ),
                        Wrap(
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            if (tablet &&
                                !textSearch &&
                                !listing &&
                                _layout != ShelfLayout.list)
                              Semantics(
                                container: true,
                                label: 'Cover size',
                                child: _coverSize(tablet),
                              ),
                            if (!_showCollections && !_offline)
                              IconButton(
                                tooltip: _unfiltered
                                    ? 'Filters'
                                    : 'Filters, $filtersOn on',
                                icon: ExcludeSemantics(
                                  child: Badge.count(
                                    count: filtersOn,
                                    isLabelVisible: !_unfiltered,
                                    child: const Icon(Icons.filter_list),
                                  ),
                                ),
                                onPressed: _chooseFilters,
                              ),
                            if (_collection case final name?
                                when _showCollections)
                              _collectionMenu(name),
                            if (!textSearch && !listing)
                              IconButton(
                                tooltip: 'View',
                                icon: const Icon(Icons.grid_view_outlined),
                                onPressed: () => _chooseView(tablet),
                              ),
                            if ((!_showCollections || _collection != null) &&
                                _decade.decade.isEmpty)
                              PopupMenuButton<String>(
                                tooltip: 'Sort shelf',
                                onSelected: (sort) {
                                  setState(() => _sort = sort);
                                  if (!_opened) {
                                    unawaited(
                                      session.local.setSetting(
                                        session.account,
                                        'librarySort',
                                        sort,
                                      ),
                                    );
                                  }
                                  unawaited(_show());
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
                      ],
                    ),
                  if (!_unfiltered && !_atHome) _chips(),
                  if (_readySource case final source?
                      when session.authenticated && !_offline)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: KeepReadyChip(session: session, source: source),
                    ),
                  if (!_atHome) const SizedBox(height: 12),
                  if (widget.device case final device? when _atHome && !_opened)
                    DeviceBooksOffer(device: device, session: session),
                  if (_loading) const LinearProgressIndicator(),
                  if (_error != null)
                    InlineError(
                      message: _error!,
                      onRetry: _cursor?.isNotEmpty == true ? _more : _load,
                    ),
                  if (listing)
                    for (final name in _collections.keys)
                      Row(
                        children: [
                          Expanded(
                            child: PaperListRow(
                              title: name,
                              trailing: '${_collections[name]!.length}',
                              onTap: () {
                                setState(() => _collection = name);
                                unawaited(_show());
                              },
                            ),
                          ),
                          _collectionMenu(name),
                        ],
                      ),
                  if (_showCollections && _collection != null)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton(
                        onPressed: () {
                          setState(() {
                            _collection = null;
                            _chosen = null;
                          });
                          unawaited(_show());
                        },
                        child: const Text('All collections'),
                      ),
                    ),
                  if (!_loading &&
                      _error == null &&
                      !_atHome &&
                      books.isEmpty &&
                      (series == null || series.isEmpty && _others == 0))
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 16),
                      child: Text(
                        _searching
                            ? 'No books match your search.'
                            : !_unfiltered
                            ? 'No books match these filters.'
                            : series != null && (_tab == 1 || _tab == 2)
                            ? 'No whole series is here yet. Choose Books under '
                                  'View to see single ones.'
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
            else if (!_loading && _atHome) ...[
              SliverToBoxAdapter(child: LookBack(session: session)),
              HomeShelves(
                session: session,
                shelves: _shelves!,
                current: book?.id,
                cover: tablet ? 130 : 104,
                onBook: _details,
                onSeries: _openSeries,
                onMenu: _menu,
                onAll: (choice) =>
                    unawaited(openShelf(context, session, choice)),
                onArrange: _arrange,
              ),
            ] else if (!_loading)
              SliverPadding(
                padding: EdgeInsets.fromLTRB(gutter, 0, gutter, 28),
                sliver: SliverLayoutBuilder(
                  builder: (context, constraints) {
                    final cover = _coverWidths[tablet]!;
                    final spacing = tablet ? 22.0 : 14.0;
                    final width = constraints.crossAxisExtent;
                    if (_grouped) {
                      return _seriesShelf(width, cover, spacing, pane);
                    }
                    return SliverShelf(
                      count: series?.length ?? books.length,
                      layout: _layout,
                      cover: cover,
                      spacing: spacing,
                      tile: (index) => series == null
                          ? _shelfBook(books[index], pane)
                          : ShelfTile.series(
                              session,
                              series[index],
                              layout: _layout,
                              onTap: (_) => _openSeries(series[index]),
                            ),
                    );
                  },
                ),
              ),
            if (!_loading && series != null && _others > 0)
              SliverPadding(
                padding: EdgeInsets.fromLTRB(gutter - 12, 0, gutter, 28),
                sliver: SliverToBoxAdapter(
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: TextButton(
                      onPressed: _showOthers,
                      child: Text(
                        _others == 1
                            ? 'One book isn’t in a series'
                            : '${DecadeRow.count(_others)} books aren’t in a '
                                  'series',
                      ),
                    ),
                  ),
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
      // Back stops choosing, or closes the pane, before it leaves the library.
      canPop: pane == null && chosen == null,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        chosen != null ? _choosing(null) : setState(() => _pane = null);
      },
      child: Scaffold(
        bottomNavigationBar: chosen == null
            ? null
            : SelectionBar(
                session: session,
                books: [...chosen.values],
                shown: books,
                collection: _showCollections ? _collection : null,
                onChoose: (books) => setState(
                  () => _chosen = {for (final book in books) book.id: book},
                ),
                onChanged: () => _choosing(null, reload: true),
                onClose: () => _choosing(null),
              ),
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
                  order: _readingOrder,
                  onClose: () => setState(() => _pane = null),
                  onChanged: () => unawaited(_load(showLoading: false)),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// A library's own cover, beside its name in the menu of libraries.
class _LibraryCover extends StatefulWidget {
  const _LibraryCover(this.session, this.path);
  final Session session;
  final String path;

  @override
  State<_LibraryCover> createState() => _LibraryCoverState();
}

class _LibraryCoverState extends State<_LibraryCover> {
  late final _file = widget.session.coverAt(widget.path);

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsetsDirectional.only(end: 10),
    child: ClipRRect(
      borderRadius: BorderRadius.circular(3),
      child: SizedBox(
        width: 24,
        height: 34,
        child: FutureBuilder(
          future: _file,
          builder: (context, snapshot) => snapshot.data == null
              ? const SizedBox()
              : Image.file(
                  snapshot.data!,
                  fit: BoxFit.cover,
                  errorBuilder: (_, _, _) => const SizedBox(),
                ),
        ),
      ),
    ),
  );
}
