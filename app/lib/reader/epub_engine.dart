import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter_readium/flutter_readium.dart' hide Chapter;
import 'package:material_ui/material_ui.dart';

import '../data/api.dart';
import '../data/models.dart';
import '../data/reading_defaults.g.dart';
import '../data/reading_settings.dart';
import '../data/sync_journal.dart';
import '../theme/paper_theme.dart';
import '../ui/highlight_style.dart';
import 'reader_engine.dart';
import 'fixed_layout.dart';
import 'page_turns.dart';
import 'footnotes.dart';
import 'spreads.dart';
import 'tap_zones.dart';

class EpubEngine extends ChangeNotifier implements ReaderEngine {
  EpubEngine({
    required this.book,
    required this.controls,
    required this.changed,
    required this.failed,
    required this.selected,
    required this.highlightTapped,
    required this.pages,
    required this.pagesChanged,
    this.linked,
    this.imageTapped,
  });

  final Book book;
  final ValueNotifier<bool> controls;
  final ValueChanged<Json> changed;
  final ValueChanged<Object> failed;
  final void Function(String action, Json locator, String? text) selected;
  final ValueChanged<String> highlightTapped;

  /// A link in the book was followed: where the reader was, and the link's
  /// href with its fragment (PR-6, PR-7). Readium has already jumped.
  final void Function(Json? from, String target)? linked;

  /// An image in the book was tapped: its href, and its caption or alt text
  /// (PR-10).
  final void Function(String href, String? caption)? imageTapped;

  /// An image of the book, by its href, for the full-screen viewer.
  ImageProvider image(String href) => _readium.imageProvider(href);

  /// One page, two, or Auto: two in landscape on wide screens (backlog A1.4).
  PageChoice pages;
  final ValueChanged<PageChoice> pagesChanged;

  /// The reader view, to turn its pages without the slide (TAB-4).
  final _viewKey = GlobalKey();
  List<SyncRecord> _highlights = [];
  PaperColors? _highlightColors;
  static const _highlightGroup = 'monterrey-highlights';
  static const _searchGroup = 'monterrey-search';
  final _readium = FlutterReadium();
  final _subscriptions = <StreamSubscription<Object?>>[];
  late Publication _publication;
  late String _path;
  late List<Locator> _positions;
  Locator? _initial;
  bool _opened = false;
  bool _ready = false;
  late EPUBPreferences _preferences;
  String _applied = '';
  late PaperColors _colors;
  late ReadingSettings _settings;
  late double _textScale;
  Size _window = Size.zero;

  /// A fixed-layout book's page size, to fit whole pages (see fixed_layout.dart).
  Size? _pageSize;

  /// What the view needs to size the text columns: the settings in effect, the
  /// system text scale (margins are a line length, backlog R2.3) and the
  /// number of columns.
  final _layout = ValueNotifier<(ReadingSettings, double, int)>((
    const ReadingSettings(),
    1.0,
    1,
  ));

  int get _columns {
    final wanted = epubColumns(
      pages,
      spreadWindow(_window),
      !book.fixed && _settings.layout == ReadingLayout.scroll,
    );
    if (book.fixed) {
      // Readium for Android pairs pages left to right whatever the book's
      // direction, so right-to-left spreads would read backwards: Auto shows
      // one page. (Two pages is still there to choose.)
      if (book.rtl && Platform.isAndroid && pages == PageChoice.auto) return 1;
      // Fixed-layout pages are scaled to fit, so two always fit.
      return wanted;
    }
    if (wanted == 1) return 1;
    // As on the web, two columns fall back to one when a column would hold
    // fewer than 40 characters (with the settings sidebar open, say).
    final width = _width ?? _window.width;
    final page = width - 2 * _edge(width, _settings);
    final column = page / 2 - 2 * _readiumGutter(page, _settings);
    return column >= _charWidth(_settings, _textScale) * 40 ? 2 : 1;
  }

  /// The least space between the screen's edge and the page, which Minimal and
  /// Slim margins shrink with the gutter.
  static double _edge(double width, ReadingSettings s) =>
      (width >= 600 ? 24.0 : 4.0) * min(1.0, s.margins.gutter * 2);

  /// The last position Readium reported while the layout was settled, with its
  /// text: where to return after a reflow (backlog R3.3).
  Locator? _anchor;
  bool _settling = false;
  Timer? _settle;
  double? _width;

  /// Holds the reader's place through a reflow (new settings, the settings
  /// sidebar, rotation): positions reported meanwhile don't move the anchor,
  /// and once the layout settles the reader goes back to it.
  ///
  /// "Settled" means Readium has gone quiet: it applies settings asynchronously
  /// and, on iOS, restores its own position after the reflow. Returning before
  /// that restore loses to it, and a few changes in a row drift a page or two.
  void _holdPlace() {
    _settling = true;
    _returned = false;
    _returnWhenQuiet();
  }

  bool _returned = false;
  static const _quiet = Duration(milliseconds: 400);

  /// (Re)starts the wait for Readium to stop moving, then returns to the anchor.
  void _returnWhenQuiet() {
    _settle?.cancel();
    _settle = Timer(_quiet, () async {
      _returned = true;
      final anchor = _anchor;
      if (_ready && anchor != null) {
        await _readium.goToLocator(anchor).catchError((Object _) => false);
      }
      // The jump's own position report lands before tracking resumes.
      _settle = Timer(_quiet, () {
        _settling = false;
      });
    });
  }

  // The reading fonts offered in the settings sheet, injected into the book.
  static final _fonts = [
    for (final (name, file) in const [
      ('Literata', 'Literata'),
      ('Newsreader', 'Newsreader'),
      ('Source Serif 4', 'SourceSerif4'),
      ('Atkinson Hyperlegible Next', 'AtkinsonHyperlegibleNext'),
    ])
      ReaderFontFamily(
        name: name,
        faces: [
          ReaderFontFace(asset: 'assets/fonts/$file.ttf'),
          ReaderFontFace(
            asset: 'assets/fonts/$file-Italic.ttf',
            style: ReaderFontStyle.italic,
          ),
        ],
      ),
  ];

  Future<void> open(
    File file,
    PaperColors colors,
    ReadingSettings settings,
    double textScale,
    Size window,
    Chapter? chapter,
    bool restart,
  ) async {
    _colors = colors;
    _settings = settings;
    _textScale = textScale;
    _window = window;
    _preferences = _paperPreferences(
      colors,
      settings,
      textScale,
      _columns,
      fixed: book.fixed,
    );
    _applied = _key(colors, settings, textScale, _columns);
    _layout.value = (settings, textScale, _columns);
    _readium.setDefaultPreferences(_preferences);
    await _readium.setCssInjections(const [
      InjectionAsset(assetPath: 'assets/reader/paper.css'),
    ]);
    // A plain path, not a file:// URL: the iOS plugin reads any non-http
    // string as a path (a URL there fails with FileSystemError, because of the
    // %20 in "Application Support"); Android accepts either.
    _publication = await _readium.openPublication(file.path);
    _path = file.path;
    if (book.fixed) _pageSize = await fixedPageSize(file.path);
    _opened = true;
    _positions = book.positions.map(Locator.fromJson).nonNulls.toList();
    _initial = chapter != null
        ? _chapter(chapter)
        : restart || book.locator == null
        ? null
        : Locator.fromJson(book.locator!);
    _subscriptions.add(_readium.onErrorEvent.listen(failed));
    _subscriptions.add(
      _readium.onReaderStatusChanged.listen((status) {
        if (status == ReadiumReaderStatus.ready) {
          _ready = true;
          if (!_shown.isCompleted) _shown.complete();
          unawaited(
            _readium.setEPUBPreferences(_preferences).catchError(failed),
          );
          unawaited(_showHighlights());
        }
      }),
    );
    _subscriptions.add(
      _readium.onTextLocatorChanged.listen((locator) {
        if (!_ready) return;
        if (!_settling) {
          _anchor = locator;
        } else if (!_returned) {
          _returnWhenQuiet(); // Readium is still reflowing: wait for quiet
        }
        changed(locator.toJson());
      }),
    );
  }

  /// Maps the reading settings onto Readium preferences. With the book's own
  /// font, no family is set so the publisher's CSS applies. A fixed-layout
  /// book shows its pages as made, one at a time or as spreads; Readium fits
  /// them to the screen and zooms them with a pinch.
  static EPUBPreferences _paperPreferences(
    PaperColors colors,
    ReadingSettings s,
    double textScale,
    int columns, {
    bool fixed = false,
  }) => EPUBPreferences(
    backgroundColor: colors.bg,
    textColor: colors.ink,
    fontFamily: s.font.family,
    fontSize: s.fontScale(textScale),
    lineHeight: s.lineHeight,
    // The view's padding sets the line length (see _padding); Readium adds its
    // gutter inside it, on each side of each column: its standard gutter, or
    // less for Minimal and Slim margins.
    pageMargins: s.margins.gutter,
    columnCount: columns == 2 ? EpubColumnCount.two : EpubColumnCount.one,
    textAlign: s.justify ? TextAlign.justify : TextAlign.start,
    hyphens: s.hyphens,
    publisherStyles: s.publisherStyles,
    scroll: !fixed && s.layout == ReadingLayout.scroll,
    spread: fixed ? (columns == 2 ? 'always' : 'never') : null,
  );

  static String _key(
    PaperColors colors,
    ReadingSettings s,
    double scale,
    int columns,
  ) =>
      '${colors.bg.toARGB32()}|${colors.ink.toARGB32()}|${s.toJson()}|$scale|$columns';

  /// Readium's own gutter on each side of each column inside the view's
  /// padding: its standard gutter, which Readium CSS widens with the page,
  /// times `pageMargins`.
  static double _readiumGutter(double page, ReadingSettings s) =>
      s.margins.gutter *
      (page >= 1200
          ? 50
          : page >= 720
          ? 40
          : page >= 560
          ? 30
          : 20);

  /// A typical line of prose, for the average character width of a font.
  static const _sample =
      'The evening light fell across the table, and she turned the page slowly; '
      'nothing in the letter was quite what anyone had expected of him.';
  static final _charWidths = <(String, double), double>{};

  /// Horizontal padding that gives lines of about the chosen margin's length
  /// (minimal ≈ 120, slim ≈ 95, narrow ≈ 80, normal ≈ 66, wide ≈ 55 characters) in the font in effect,
  /// in each of [columns] columns.
  static double _padding(
    double width,
    ReadingSettings s,
    double textScale,
    int columns,
  ) {
    final line = _charWidth(s, textScale) * s.margins.chars;
    // The gutter depends on the page width the padding leaves: settle both.
    final edge = _edge(width, s);
    var padding = edge;
    for (var i = 0; i < 3; i++) {
      final gutter = _readiumGutter(width - 2 * padding, s);
      padding = max(edge, (width - columns * (line + 2 * gutter)) / 2);
    }
    return padding;
  }

  /// The average width of a character of prose in the reading font.
  static double _charWidth(ReadingSettings s, double textScale) {
    final family = s.font.family ?? 'Literata';
    final px = ReadingDefaults.basePx * s.fontScale(textScale);
    return _charWidths.putIfAbsent((family, px), () {
      final painter = TextPainter(
        text: TextSpan(
          text: _sample,
          style: TextStyle(fontFamily: family, fontSize: px),
        ),
        textDirection: TextDirection.ltr,
        textScaler: TextScaler.noScaling,
      )..layout();
      final w = painter.width / _sample.length;
      painter.dispose();
      return w;
    });
  }

  /// The book's language (a BCP 47 tag), for looking words up.
  String? get language => _publication.metadata.languages.firstOrNull;

  @override
  int get pageCount => _positions.isEmpty ? book.pageCount : _positions.length;

  final _shown = Completer<void>();

  @override
  Future<void> get shown => _shown.future;

  @override
  bool get rtl => book.rtl;

  @override
  bool get tapTurns => book.fixed || _settings.layout == ReadingLayout.paged;

  @override
  Widget view() => ValueListenableBuilder(
    valueListenable: _layout,
    builder: (context, layout, child) => LayoutBuilder(
      builder: (context, constraints) {
        // The page got wider or narrower: keep the reader's place.
        // Turned sideways, or the sidebar opened: the number of columns may
        // change too.
        final window = MediaQuery.sizeOf(context);
        if (_width != constraints.maxWidth || window != _window) {
          if (_width != null && _width != constraints.maxWidth && _ready) {
            _holdPlace();
          }
          _width = constraints.maxWidth;
          _window = window;
          WidgetsBinding.instance.addPostFrameCallback((_) => _update());
        }
        if (book.fixed) {
          // Readium fits fixed-layout pages to the width of their slots, so
          // the slots take the pages' shape. The margins beside them work like
          // the pages: a tap shows the controls, a swipe turns the page.
          final margin = _fixedPadding(context, constraints.biggest, layout.$3);
          return Stack(
            fit: StackFit.expand,
            children: [
              _margins(paged: true),
              Row(
                children: [
                  SizedBox(width: margin),
                  Expanded(child: child!),
                  SizedBox(width: margin),
                ],
              ),
            ],
          );
        }
        // The margins beside the text work like the page: Readium's own
        // rule, worked out over the whole width (TAB-1).
        return Stack(
          fit: StackFit.expand,
          children: [
            _margins(paged: layout.$1.layout == ReadingLayout.paged),
            AnimatedPadding(
              duration: MediaQuery.disableAnimationsOf(context)
                  ? Duration.zero
                  : const Duration(milliseconds: 180),
              curve: Curves.easeOut,
              padding: EdgeInsets.symmetric(
                horizontal: _padding(
                  constraints.maxWidth,
                  layout.$1,
                  layout.$2,
                  layout.$3,
                ),
              ),
              child: child,
            ),
          ],
        );
      },
    ),
    child: ReadiumReaderWidget(
      key: _viewKey,
      publication: _publication,
      initialLocator: _initial,
      shouldShowControls: controls,
      loadingWidget: const Center(child: CircularProgressIndicator()),
      fontFamilyDeclarations: _fonts,
      // iOS has the system Look Up (and Search Web with it); Android has no
      // dictionary of its own, so Look up is ours there (see lookup.dart).
      allowedDefaultActions: {
        DefaultSelectionAction.copy,
        if (Platform.isIOS) DefaultSelectionAction.lookup,
      },
      selectionActions: [
        const SelectionAction(id: 'quote', title: 'Quote'),
        const SelectionAction(id: 'note', title: 'Note'),
        if (Platform.isAndroid)
          const SelectionAction(id: 'lookup', title: 'Look up'),
        const SelectionAction(id: 'search', title: 'Search in book'),
        if (Platform.isAndroid)
          const SelectionAction(id: 'copy', title: 'Copy'),
      ],
      onSelectionAction: (event) =>
          selected(event.actionId, event.locator.toJson(), event.selectedText),
      onInternalLinkActivated: (event) =>
          linked?.call(event.from?.toJson(), event.target.href),
      onImageTapped: (event) =>
          imageTapped?.call(event.href, event.caption ?? event.alt),
      onDecorationInteraction: (event) {
        if (event.group == _highlightGroup) {
          highlightTapped(event.decorationId);
        }
      },
    ),
  );

  /// Behind the reader view, so it only gets taps and swipes on the margins
  /// beside the text or the fixed-layout pages.
  Widget _margins({required bool paged}) => PageMargins(
    rtl: book.rtl,
    paged: paged,
    // Without the slide, always: Readium turns the page instantly on a tap
    // in the text, so a tap in the margin does the same (TAB-4).
    turn: (forward) {
      controls.value = false;
      unawaited(
        turnReadium(
          _readium,
          _viewKey.currentContext,
          forward: forward,
          animated: false,
        ).catchError((Object _) {}),
      );
    },
    toggleControls: () => controls.value = !controls.value,
  );

  /// The padding for fixed-layout pages, worked out once for each window size
  /// and number of pages. Readium sizes a page as it loads it and doesn't fit
  /// it again, so the reader's controls coming and going (which resizes the
  /// reader) mustn't change the pages' slots.
  (Size, int, double)? _fixedSlots;
  double _fixedPadding(BuildContext context, Size view, int columns) {
    final window = MediaQuery.sizeOf(context);
    if (_fixedSlots case (final w, final c, final padding)
        when w == window && c == columns) {
      return padding;
    }
    // On Android Readium's navigator also keeps clear of the system bars,
    // wherever the reader is on the screen.
    final bars = Platform.isAndroid
        ? MediaQuery.viewPaddingOf(context).vertical
        : 0.0;
    final padding = fixedPadding(
      Size(view.width, view.height - bars),
      _pageSize,
      columns,
    );
    _fixedSlots = (window, columns, padding);
    return padding;
  }

  Locator? _chapter(Chapter chapter) {
    String normalize(String href) =>
        Uri.tryParse(href)?.toString().replaceFirst(RegExp(r'^/+'), '') ?? href;
    for (final link in _publication.tocFlattened) {
      if (normalize(link.href) == normalize(chapter.href)) {
        return _publication.locatorFromLink(link);
      }
    }
    if (_positions.isNotEmpty && chapter.start > 0) {
      return _positions[(chapter.start - 1).clamp(0, _positions.length - 1)];
    }
    return null;
  }

  @override
  Future<void> jump(Chapter chapter) async {
    final target = _chapter(chapter);
    if (target == null || !await _readium.goToLocator(target)) {
      throw const AppError('This chapter could not be opened.');
    }
  }

  @override
  Future<void> goTo(Json locator) async {
    final target = Locator.fromJson(locator);
    if (target == null || !await _readium.goToLocator(target)) {
      throw const AppError('This reading position could not be opened.');
    }
  }

  /// The footnote or endnote [target] points to, when it is one (PR-7).
  Future<Footnote?> footnote(String target, {String? from}) =>
      readFootnote(_path, targetHref: target, sourceHref: from);

  /// Opens a place in the book by its href, with its fragment.
  /// The print edition's page numbers, when the EPUB has a page list (PR-5).
  List<String> get printPages => [
    for (final link in _publication.pageList) link.title?.trim() ?? '',
  ];

  Future<void> goToPrintPage(int index) async {
    final link = _publication.pageList[index];
    if (!await _readium.goByLink(link, _publication)) {
      throw const AppError('This page could not be opened.');
    }
  }

  Future<void> goToHref(String href) async {
    if (!await _readium.goByLink(Link(href: href), _publication)) {
      throw const AppError('This place in the book could not be opened.');
    }
  }

  /// Full-text search in the open book (Readium's search service; works offline).
  Future<List<TextSearchResult>> search(String query) =>
      _readium.searchInPublication(query);

  /// Jumps to a search result and marks the match until the next search.
  Future<void> showSearchResult(Locator locator, PaperColors colors) async {
    if (!await _readium.goToLocator(locator)) {
      throw const AppError('This match could not be opened.');
    }
    try {
      await _readium.applyDecorations(_searchGroup, [
        ReaderDecoration(
          id: 'search-hit',
          locator: locator,
          style: ReaderDecorationStyle(
            style: DecorationStyle.highlight,
            tint: colors.accent.withValues(alpha: 0.45),
          ),
        ),
      ]);
    } catch (_) {
      // The jump matters more than the mark.
    }
  }

  Future<void> setHighlights(
    List<SyncRecord> records,
    PaperColors colors,
  ) async {
    final unchanged =
        records.length == _highlights.length &&
        records.indexed.every((pair) {
          final old = _highlights[pair.$1];
          return pair.$2.id == old.id && pair.$2.updatedAt == old.updatedAt;
        });
    if (unchanged && _highlightColors == colors) return;
    _highlights = records;
    _highlightColors = colors;
    if (_ready) await _showHighlights();
  }

  Future<void> _showHighlights() async {
    final colors = _highlightColors;
    if (colors == null) return;
    final decorations = <ReaderDecoration>[];
    for (final record in _highlights) {
      final locator = Locator.fromJson(record.value['locator'] as Json);
      if (locator == null) continue;
      decorations.add(
        ReaderDecoration(
          id: record.id,
          locator: locator,
          style: ReaderDecorationStyle(
            style: DecorationStyle.highlight,
            tint: highlightTint(
              colors,
              record.value['color'] as String? ?? 'paper',
            ),
          ),
        ),
      );
    }
    try {
      await _readium.applyDecorations(_highlightGroup, decorations);
    } catch (_) {
      // A navigator being closed may discard a late decoration update.
    }
  }

  @override
  Future<void> seek(int page) async {
    if (_positions.isEmpty) return;
    if (!await _readium.goToLocator(
      _positions[(page - 1).clamp(0, _positions.length - 1)],
    )) {
      throw const AppError('This page could not be opened.');
    }
  }

  @override
  Future<void> preferences(
    PaperColors colors,
    ReadingSettings settings,
    double textScale,
  ) async {
    _colors = colors;
    _settings = settings;
    _textScale = textScale;
    await _update();
  }

  Future<void> setPages(PageChoice value) async {
    if (value == pages) return;
    pages = value;
    notifyListeners();
    pagesChanged(value);
    await _update();
  }

  /// Applies the settings, window and page choice in effect, if they changed.
  Future<void> _update() async {
    if (_closed) return;
    final columns = _columns;
    final key = _key(_colors, _settings, _textScale, columns);
    if (key == _applied) return;
    _applied = key;
    _preferences = _paperPreferences(
      _colors,
      _settings,
      _textScale,
      columns,
      fixed: book.fixed,
    );
    _layout.value = (_settings, _textScale, columns);
    if (!_ready) return;
    _holdPlace();
    await _readium.setEPUBPreferences(_preferences);
  }

  bool _closed = false;

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    for (final subscription in _subscriptions) {
      await subscription.cancel();
    }
    _settle?.cancel();
    _layout.dispose();
    dispose();
    if (_opened) await _readium.closePublication();
  }
}
