import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:flutter_readium/flutter_readium.dart' hide Chapter;
import 'package:material_ui/material_ui.dart';

import '../data/api.dart';
import '../data/book_file.dart';
import '../data/models.dart';
import '../data/reading_defaults.g.dart';
import '../data/reading_marks.dart';
import '../data/reading_settings.dart';
import '../data/reading_sync.dart';
import '../data/sync_journal.dart';
import '../theme/paper_theme.dart';
import '../ui/highlight_style.dart';
import '../data/server_fonts.dart';
import 'book_fonts.dart';
import 'device_voice.dart';
import 'ios_page_script.dart';
import 'narration.dart';
import 'page_files.dart';
import 'page_taps.dart';
import 'print_page_list.dart';
import 'read_aloud.dart';
import 'reader_engine.dart';
import 'reading_aids.dart';
import 'readium_aloud.dart';
import 'fixed_layout.dart';
import 'page_turns.dart';
import 'pencil.dart';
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
    this.drawingTapped,
    this.textStepped,
    this.tapZones = usualTaps,
    this.pageTurn = instantTurns,
    this.rulerLines = noRuler,
  });

  /// How pages turn (B3.12).
  final ValueGetter<PageTurn> pageTurn;

  /// Lines the reading ruler shows, 0 for none (B3.11).
  final ValueGetter<int> rulerLines;

  /// What a tap at the sides does (B5.3).
  final ValueGetter<TapZones> tapZones;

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

  /// A drawing (SVG) in the book was tapped (B3.3).
  final ValueChanged<Drawing>? drawingTapped;

  /// A pinch asked for the next larger text size, or smaller (B3.7).
  final ValueChanged<bool>? textStepped;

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
  ReadingSettings _settings = const ReadingSettings();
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
      book.fixed ? spreadWindow(_window) : textSpreadWindow(_window),
      !book.fixed && _settings.layout == ReadingLayout.scroll,
    );
    if (book.fixed) {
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
      (width >= _tablet ? 24.0 : 4.0) * min(1.0, s.margins.gutter * 2);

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

  /// The reader moved on while the layout was settling (a page turned as a
  /// panel closed): there's no going back to the place before it.
  void _letGo() {
    if (_settling) _anchor = null;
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
  /// The bundled fonts are variable, with a weight axis. Each is declared at
  /// the weights reading uses, so the WebView draws bold from the font
  /// instead of thickening the regular (B3.2).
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
          for (final weight in const [400, 600, 700]) ...[
            ReaderFontFace(asset: 'assets/fonts/$file.ttf', weight: weight),
            ReaderFontFace(
              asset: 'assets/fonts/$file-Italic.ttf',
              style: ReaderFontStyle.italic,
              weight: weight,
            ),
          ],
        ],
      ),
  ];

  /// Whether text is drawn bolder, following the system's Bold Text (B3.2).
  /// Set before [open] and [preferences].
  bool boldText = false;

  /// Readium's font weight is a multiple of 400: 1.5 is semibold, the weight
  /// iOS Bold Text gives body text.
  static const _boldWeight = 1.5;

  Future<void> open(
    File file,
    PaperColors colors,
    ReadingSettings settings,
    double textScale,
    Size window,
    Chapter? chapter,
    bool restart,
  ) async {
    namesFont = await epubNamesFont(file);
    _narration = await epubNarration(file.path);
    controls.addListener(_turnAtChapterEdge);
    _colors = colors;
    _settings = _asRead(settings);
    _textScale = textScale;
    _window = window;
    _preferences = paperPreferences(
      colors,
      _settings,
      textScale,
      _columns,
      fixed: book.fixed,
      boldText: boldText,
      gutter: _gutter,
    );
    _applied = _key(colors, _settings, textScale, _columns, _gutter);
    _layout.value = (_settings, textScale, _columns);
    _readium.setDefaultPreferences(_preferences);
    if (Platform.isIOS) await IosPageScript.instance.ready();
    await _readium.setCssInjections([
      for (final path in PageFiles.css(fixed: book.fixed))
        InjectionAsset(assetPath: path),
    ]);
    // A plain path, not a file:// URL: the iOS plugin reads any non-http
    // string as a path (a URL there fails with FileSystemError, because of the
    // %20 in "Application Support"); Android accepts either.
    _publication = await _readium.openPublication(file.path);
    _path = file.path;
    _printed = PrintPageList(
      [for (final link in _publication.pageList) (link.href, link.title ?? '')],
      [for (final link in _publication.readingOrder) link.href],
    );
    // Added as each page of the book loads, which is after this.
    if (Platform.isAndroid) {
      await _readium.setJavaScriptInjections([
        for (final path in PageFiles.androidScripts(
          fixed: book.fixed,
          printed: !_printed.isEmpty,
        ))
          InjectionAsset(assetPath: path),
      ]);
    }
    if (book.fixed) _pageSize = await fixedPageSize(file.path);
    _opened = true;
    _positions = book.positions.map(Locator.fromJson).nonNulls.toList();
    _initial = chapter != null
        ? _chapter(chapter)
        : restart || book.locator == null
        ? null
        : Locator.fromJson(book.locator!);
    _subscriptions.add(
      _readium.onErrorEvent.listen((error) {
        // A sentence that couldn't be read aloud isn't a book that can't be.
        if (error.codeEnum.category != ReadiumErrorCategory.tts) failed(error);
      }),
    );
    _subscriptions.add(
      _readium.onReaderStatusChanged.listen((status) {
        if (status == ReadiumReaderStatus.ready) {
          _ready = true;
          _tellTapZones();
          tellAids();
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
        _locatorNow = locator;
        if (!_ready) return;
        _tellShown(locator);
        _tellTapZones(); // a page just loaded doesn't know them yet
        tellAids();
        if (!_settling || _anchor == null) {
          _anchor = locator;
        } else if (!_returned) {
          _returnWhenQuiet(); // Readium is still reflowing: wait for quiet
        }
        changed(_withPrintedPage(locator));
      }),
    );
  }

  /// Whether the book names a font of its own (B3.1); null until it's known
  /// or when the file can't be read, so Book's own stays available.
  bool? namesFont;

  /// The uploaded fonts this book can be read in (B3.9). Readium learns its
  /// fonts when a book opens: one that arrives later waits for the next.
  final List<ServerFont> serverFonts = ServerFonts.instance.servable;

  /// iOS: whether Look up is the app's rather than the system's. Set before
  /// the book shows; the menu keeps to it while the book is open.
  bool ownLookUp = false;

  /// The settings as read: Book's own falls back to Literata when the book
  /// names no font.
  ReadingSettings _asRead(ReadingSettings s) {
    final font = fontFor(s.font, namesFont);
    // One the open book can't load reads in the default font.
    if (s.serverFont != null && !serverFonts.any((f) => f.id == s.serverFont)) {
      return s.copyWith(font: font);
    }
    // An uploaded font (B3.9) is kept as chosen.
    return font == s.font ? s : s.copyWith(font: font);
  }

  /// Maps the reading settings onto Readium preferences. With the book's own
  /// font, no family is set so the publisher's CSS applies. A fixed-layout
  /// book shows its pages as made, one at a time or as spreads; Readium fits
  /// them to the screen and zooms them with a pinch.
  @visibleForTesting
  static EPUBPreferences paperPreferences(
    PaperColors colors,
    ReadingSettings s,
    double textScale,
    int columns, {
    bool fixed = false,
    bool boldText = false,
    double? gutter,
  }) => EPUBPreferences(
    backgroundColor: colors.bg,
    textColor: colors.ink,
    fontFamily: s.family,
    fontSize: s.fontScale(textScale),
    lineHeight: s.lineHeight,
    // The view's padding sets the line length (see _padding); Readium adds its
    // gutter inside it, on each side of each column: its standard gutter, or
    // less for Minimal and Slim margins and on a small tablet (see fit).
    pageMargins: gutter ?? s.margins.gutter,
    columnCount: columns == 2 ? EpubColumnCount.two : EpubColumnCount.one,
    textAlign: s.justify ? TextAlign.justify : TextAlign.start,
    hyphens: s.hyphens,
    publisherStyles: s.publisherStyles,
    // Spacing as on the web and the desktop (B3.2); 0 leaves the book's own.
    // Readium halves letter spacing (rem = value / 2), so it's doubled here.
    paragraphSpacing: s.paragraphSpacing > 0 ? s.paragraphSpacing : null,
    letterSpacing: s.letterSpacing > 0 ? s.letterSpacing * 2 : null,
    wordSpacing: s.wordSpacing > 0 ? s.wordSpacing : null,
    fontWeight: boldText ? _boldWeight : null,
    scroll: !fixed && s.layout == ReadingLayout.scroll,
    spread: fixed ? (columns == 2 ? 'always' : 'never') : null,
  );

  String _key(
    PaperColors colors,
    ReadingSettings s,
    double scale,
    int columns,
    double gutter,
  ) =>
      '${colors.bg.toARGB32()}|${colors.ink.toARGB32()}|${s.toJson()}|$scale|$columns|$boldText|$gutter';

  /// Readium's own gutter on each side of each column inside the view's
  /// padding: its standard gutter, which Readium CSS widens with the page,
  /// times `pageMargins`.
  static double _readiumGutter(double page, ReadingSettings s) =>
      s.margins.gutter * _standardGutter(page);

  static double _standardGutter(double page) => (page >= 1200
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

  /// The view's horizontal padding and Readium's gutter (as a factor of its
  /// standard one) that give lines of about the chosen margin's length
  /// (minimal ≈ 120, slim ≈ 95, narrow ≈ 80, normal ≈ 66, wide ≈ 55 characters) in the font in effect,
  /// in each of [columns] columns.
  ///
  /// On a small tablet held upright a larger text size leaves no room for the
  /// line and the margins. The margins give way first (B3.10): a single column
  /// keeps Normal's length, or the choice's own if that's shorter, until the
  /// text is [_leastSide] from the screen's edges. Phones never have the room,
  /// so they keep their margins.
  @visibleForTesting
  static ({double padding, double gutter}) fit(
    double width,
    ReadingSettings s,
    double textScale,
    int columns,
  ) {
    final character = _charWidth(s, textScale);
    final line = character * s.margins.chars;
    // The gutter depends on the page width the padding leaves: settle both.
    final edge = _edge(width, s);
    var padding = edge;
    for (var i = 0; i < 3; i++) {
      final gutter = _readiumGutter(width - 2 * padding, s);
      padding = max(edge, (width - columns * (line + 2 * gutter)) / 2);
    }
    final gutter = _readiumGutter(width - 2 * padding, s);
    final kept = character * min(s.margins.chars, MarginChoice.normal.chars);
    if (columns == 1 &&
        width >= _tablet &&
        width - 2 * (padding + gutter) < kept) {
      final side = max(_leastSide, (width - kept) / 2);
      if (side < padding + gutter) {
        padding = max(4, side - gutter);
        return (
          padding: padding,
          gutter: (side - padding) / _standardGutter(width - 2 * padding),
        );
      }
    }
    return (padding: padding, gutter: s.margins.gutter);
  }

  static const _tablet = 600.0;

  /// The least space beside a line that needs the room.
  static const _leastSide = 16.0;

  double get _gutter => book.fixed
      ? _settings.margins.gutter
      : fit(_width ?? _window.width, _settings, _textScale, _columns).gutter;

  /// The average width of a character of prose in the reading font.
  static double _charWidth(ReadingSettings s, double textScale) {
    // A WOFF2 upload can't be measured in Flutter: Literata stands in.
    final kept = ServerFonts.instance.byId(s.serverFont);
    final family = kept != null && kept.format != 'woff2'
        ? kept.cssFamily
        : s.font.family ?? 'Literata';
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

  /// The recording of its text that came with the book (B15.6): the SMIL file
  /// of each chapter that has one.
  Map<String, String> _narration = const {};
  static const _aloudGroup = 'monterrey-aloud';
  static const _aloudTint = Color(0x66E0A04A);

  /// Reads the book aloud from the page being shown (B15.5).
  ReadAloud aloud({
    required AloudChoices choices,
    required String? deviceLanguage,
  }) {
    unawaited(
      _pagesChannel.invokeMethod<void>('quiet').catchError((Object _) {}),
    );
    if (_narration.isEmpty) {
      return ReadiumAloud(
        readium: _readium,
        tint: _aloudTint,
        language: language,
        choices: choices,
        deviceLanguage: deviceLanguage,
      );
    }
    final recordings = _recordings ??= NarrationFiles(_path);
    final chapters = <String, Set<String>>{};
    for (final chapter in book.contents) {
      final (file, id) = _place(chapter.href);
      if (id.isNotEmpty) (chapters[file] ??= {}).add(id);
    }
    return SentenceAloud(
      source: NarratedSentences(
        smil: _narration,
        files: [
          for (final link in _publication.readingOrder) _place(link.href).$1,
        ],
        chapters: chapters,
        read: (path) => epubText(_path, path),
        sound: recordings.path,
        here: () => (
          file: _place(_locatorNow?.href ?? '').$1,
          progression: _locatorNow?.locations?.progression ?? 0,
          ids: _ids,
        ),
        shown: _showNarrated,
      ),
      device: DeviceVoice(),
      title: book.title,
      author: book.author,
      language: language,
      choices: choices,
    );
  }

  NarrationFiles? _recordings;

  /// What starts on the screen, when the page has said (screen-span.js).
  Set<String>? _ids;

  /// A file in the book and the id in it, unescaped.
  static (String, String) _place(String href) {
    String plain(String text) {
      try {
        return Uri.decodeComponent(text);
      } on ArgumentError {
        return text;
      }
    }

    final at = href.indexOf('#');
    return at < 0
        ? (plain(href), '')
        : (plain(href.substring(0, at)), plain(href.substring(at + 1)));
  }

  /// Marks the words being played, on their page.
  Future<void> _showNarrated(Clip? clip) async {
    if (_closed) return;
    if (clip == null) return _readium.applyDecorations(_aloudGroup, const []);
    final at = _locatorNow;
    final file = Uri(path: clip.href).toString();
    final there =
        at != null &&
        _place(at.href).$1 == clip.href &&
        (book.fixed || clip.id.isEmpty || (_ids?.contains(clip.id) ?? false));
    if (!there) {
      // Words the recording has and the page doesn't are still played.
      await _readium
          .goByLink(
            Link(
              href: clip.id.isEmpty
                  ? file
                  : '$file#${Uri.encodeComponent(clip.id)}',
            ),
            _publication,
          )
          .catchError((Object _) => false);
    }
    await _readium.applyDecorations(_aloudGroup, [
      if (clip.id.isNotEmpty)
        ReaderDecoration(
          id: 'read-aloud',
          locator: Locator(
            href: file,
            type: 'application/xhtml+xml',
            locations: Locations(fragments: [clip.id]),
          ),
          style: ReaderDecorationStyle(
            style: DecorationStyle.highlight,
            tint: _aloudTint,
          ),
        ),
    ]);
  }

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
  bool get turning => false;

  @override
  bool get rolls => !tapTurns;

  @override
  Future<Rolling> roll(double pace) async =>
      switch (await ReadingAids.page({'scroll': pace}, all: pace == 0)) {
        'on' => Rolling.on,
        'end' => Rolling.end,
        _ => Rolling.off,
      };

  /// Moves the ruler to the next lines, or those before; false at the end of
  /// the page, which then turns.
  Future<bool> moveRuler(bool forward) async =>
      await ReadingAids.page({'step': forward}) == 'moved';

  /// Whether a turn slides or fades, so Readium, which turns at once on a tap,
  /// doesn't get the taps at the sides.
  bool get _turnShows =>
      pageTurn() == PageTurn.fade ||
      turnSlides(_viewKey.currentContext, pageTurn());

  /// Tells the pages about the ruler and the taps to hold (aids.js), again as
  /// others load.
  void tellAids() {
    if (book.fixed || !_ready || _closed) return;
    final ruler = rulerLines(), held = tapTurns && _turnShows;
    if (ruler == 0 && !held && !_aided) return;
    _aided = ruler > 0 || held;
    final paper = _colors.bg.toARGB32() & 0xFFFFFF;
    void tell() => unawaited(
      ReadingAids.page({
        'look': {
          'ruler': ruler,
          'paper': '#${paper.toRadixString(16).padLeft(6, '0')}',
          'scrolled': !tapTurns || _scrollsVertically,
          'rtl': book.rtl,
          'zones': tapZones().name,
          'held': held && !_scrollsVertically,
        },
      }, all: true).catchError((Object _) => ''),
    );
    tell();
    _aidAgain?.cancel();
    _aidAgain = Timer(const Duration(milliseconds: 600), tell);
  }

  bool _aided = false;
  Timer? _aidAgain;

  /// A tap may have been for the ruler, or held for the app to turn the page.
  Future<void> _aidTapped() async {
    if (!_aided) return;
    final shown = controls.value;
    try {
      final tap = await ReadingAids.tapped();
      if (tap == null || _closed) return;
      if (tap == 'ruler') {
        controls.value = shown; // the tap may have reached Readium too
      } else {
        _tapTurn(tap == 'forward');
      }
    } catch (_) {
      // The page has gone, or has no script.
    }
  }

  /// Readium keeps its own pages.
  @override
  void freeMemory() {}

  @override
  bool get wheelTurns => tapTurns;

  @override
  Widget view() => ValueListenableBuilder(
    valueListenable: _layout,
    builder: (context, layout, child) => LayoutBuilder(
      builder: (context, constraints) {
        // The page or the window changed size: keep the reader's place. A
        // stacked split changes only the height (B5.6).
        // Turned sideways, or the sidebar opened: the number of columns may
        // change too.
        final window = MediaQuery.sizeOf(context);
        if (_width != constraints.maxWidth || window != _window) {
          if (_width != null && _ready) _holdPlace();
          _width = constraints.maxWidth;
          _window = window;
          WidgetsBinding.instance.addPostFrameCallback((_) => _update());
        }
        if (book.fixed) {
          // Readium fits fixed-layout pages to the width of their slots, so
          // the slots take the pages' shape. The margins beside them work like
          // the pages: a tap shows the controls, a swipe turns the page.
          final margin = _fixedPadding(context, constraints.biggest, layout.$3);
          return SideTaps(
            rtl: book.rtl,
            zones: tapZones,
            all: () => _turnShows,
            turn: _tapTurn,
            toggleControls: () => controls.value = !controls.value,
            child: Stack(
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
            ),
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
                horizontal: fit(
                  constraints.maxWidth,
                  layout.$1,
                  layout.$2,
                  layout.$3,
                ).padding,
              ),
              child: child,
            ),
          ],
        );
      },
    ),
    child: _withPencil(
      ReadiumReaderWidget(
        key: _viewKey,
        publication: _publication,
        initialLocator: _initial,
        shouldShowControls: controls,
        // Without this the book's text is hidden from VoiceOver and TalkBack (B15.1).
        allowScreenReaderNavigation: true,
        loadingWidget: const Center(child: CircularProgressIndicator()),
        fontFamilyDeclarations: [
          ..._fonts,
          // Fonts an admin uploaded, kept on this device (B3.9).
          for (final f in serverFonts)
            ReaderFontFamily(
              name: f.cssFamily,
              faces: [ReaderFontFace(asset: f.assetPath)],
            ),
        ],
        // iOS has the system Look Up (and Search Web with it) and Translate;
        // Android has no dictionary of its own, so Look up is ours there (see
        // lookup.dart). It's ours on iOS too when there's a dictionary to
        // search or words are kept (B4.6, B4.7), with the system's one tap
        // further.
        allowedDefaultActions: {
          DefaultSelectionAction.copy,
          if (Platform.isIOS && !ownLookUp) DefaultSelectionAction.lookup,
          if (Platform.isIOS) DefaultSelectionAction.translate,
        },
        selectionActions: [
          const SelectionAction(id: 'quote', title: 'Quote'),
          const SelectionAction(id: 'note', title: 'Note'),
          if (Platform.isAndroid || ownLookUp)
            const SelectionAction(id: 'lookup', title: 'Look up'),
          if (Platform.isAndroid)
            const SelectionAction(id: 'translate', title: 'Translate'),
          const SelectionAction(id: 'search', title: 'Search in book'),
          if (Platform.isAndroid)
            const SelectionAction(id: 'copy', title: 'Copy'),
        ],
        onSelectionAction: (event) => selected(
          event.actionId,
          event.locator.toJson(),
          event.selectedText,
        ),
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
    ),
  );

  /// A pencil dragged over the text highlights it (B7.5). Fixed-layout pages
  /// are left to turn.
  Widget _withPencil(Widget reader) {
    final page = _withEdgeTaps(reader);
    if (book.fixed) return page; // Readium zooms its pages with a pinch
    return PinchSteps(
      started: _pinchStarted,
      stepped: (larger) => textStepped?.call(larger),
      ended: _pinchEnded,
      child: QuickTaps(
        tapped: _pageTapped,
        child: PencilDrags(told: _pencil, child: page),
      ),
    );
  }

  /// The page may move under the first finger of a pinch: it goes back to where
  /// it was once the fingers lift.
  Locator? _pinchedAt;

  void _pinchStarted() {
    _settle?.cancel();
    _pinchedAt = _anchor;
    _settling = true;
    _returned = true;
  }

  void _pinchEnded() {
    _anchor = _pinchedAt ?? _anchor;
    _holdPlace();
  }

  bool _asking = false;

  /// Readium says nothing of a tap on a drawing, so the page is asked.
  Future<void> _pageTapped(Offset at) async {
    unawaited(_aidTapped());
    final told = drawingTapped;
    if (told == null || _asking || !_ready) return;
    _asking = true;
    final shown = controls.value;
    try {
      final drawing = await tappedDrawing(
        () => _pagesChannel.invokeMethod<String>('drawing', {
          'x': at.dx,
          'y': at.dy,
        }),
      );
      if (drawing == null || _closed) return;
      controls.value = shown; // the tap may have reached Readium too
      told(drawing);
    } catch (_) {
      // The page has gone, or has no script: nothing to show.
    } finally {
      _asking = false;
    }
  }

  Future<bool> _pencil(PencilStep step, Offset at) async {
    final answer = await _pagesChannel.invokeMethod<String>('pencil', {
      'step': step.name,
      'x': at.dx,
      'y': at.dy,
    });
    if (step != PencilStep.end) return answer == 'true';
    final here = _locatorNow;
    if (here == null || answer == null || answer.isEmpty) return false;
    final text = jsonDecode(answer) as Json;
    selected('pencil', {
      ...here.toJson(),
      'text': text,
    }, text['highlight'] as String?);
    return true;
  }

  Locator? _locatorNow;

  /// Turns a two-page spread from the margins (B3.4). flutter_readium turns
  /// fixed-layout books one page of the reading order at a time, so from the
  /// first page of a spread "forward" is the page beside it, and nothing
  /// moves. Readium pairs the cover alone and the rest two by two.
  Future<void> _turnSpread(bool forward) async {
    final at = _locatorNow;
    if (at == null) return;
    final order = _publication.readingOrder;
    String plain(String href) =>
        href.split('#').first.replaceFirst(RegExp(r'^/+'), '');
    final page = order.indexWhere((link) => plain(link.href) == plain(at.href));
    final target = spreadTurnTarget(page, order.length, forward: forward);
    if (target == null) return;
    final locator = _publication.locatorFromLink(order[target]);
    if (locator != null) await _readium.goToLocator(locator);
  }

  /// Readium for Android scrolls vertical text and ignores taps on it. An
  /// injected script scrolls by a screen on an edge tap (vertical-taps.js);
  /// at a chapter's start or end it lets the tap through, and the app turns
  /// to the next or previous chapter here (B3.4).
  Widget _withEdgeTaps(Widget reader) => _scrollsVertically
      ? EdgeTaps(rtl: book.rtl, zones: tapZones, turn: _edgeTurn, child: reader)
      : reader;

  bool get _scrollsVertically =>
      Platform.isAndroid &&
      readiumScrollsVerticalText(
        languages: _publication.metadata.languages,
        rtl: book.rtl,
        fixed: book.fixed,
      );

  (DateTime, bool)? _edgeTap;

  /// An edge tap: the script has scrolled already, unless the text was at
  /// its start or end. Then Readium reports the tap, which shows or hides the
  /// controls ([_turnAtChapterEdge]).
  void _edgeTurn(bool forward) => _edgeTap = (DateTime.now(), forward);

  void _turnAtChapterEdge() {
    final tap = _edgeTap;
    if (tap == null) return;
    _edgeTap = null;
    if (DateTime.now().difference(tap.$1) > const Duration(milliseconds: 700)) {
      return;
    }
    controls.value = false;
    unawaited(
      turnReadium(
        _readium,
        _viewKey.currentContext,
        forward: tap.$2,
        animated: false,
      ).catchError((Object _) {}),
    );
  }

  static const _pagesChannel = MethodChannel('dev.monterrey/pages');
  TapZones _toldZones = TapZones.sides;
  Timer? _tellAgain;

  /// Tells the pages on show what a tap at their sides does: Readium takes the
  /// taps on the text, and only knows the usual zones (tap-zones.js).
  void _tellTapZones() {
    final zones = tapZones();
    if (book.fixed) return; // see SideTaps
    // The usual ones are what a page starts with.
    if (zones == TapZones.sides && _toldZones == TapZones.sides) return;
    _toldZones = zones;
    void tell() => unawaited(
      _pagesChannel
          .invokeMethod<void>('tapZones', {'mode': zones.name, 'rtl': book.rtl})
          .catchError((Object _) {}),
    );
    tell();
    // And once more for a page that was still loading.
    _tellAgain?.cancel();
    _tellAgain = Timer(const Duration(milliseconds: 600), tell);
  }

  String? _toldShown;

  /// Has the players of the pages that aren't shown stop (media.js).
  void _tellShown(Locator at) {
    final (file, _) = _place(at.href);
    if (file == _toldShown) return;
    final first = _toldShown == null;
    _toldShown = file;
    if (first) return;
    unawaited(
      _pagesChannel.invokeMethod<void>('shown', file).catchError((Object _) {}),
    );
  }

  /// Behind the reader view, so it only gets taps and swipes on the margins
  /// beside the text or the fixed-layout pages.
  Widget _margins({required bool paged}) => PageMargins(
    rtl: book.rtl,
    zones: tapZones,
    paged: paged,
    turn: _tapTurn,
    toggleControls: () => controls.value = !controls.value,
  );

  void _tapTurn(bool forward) {
    controls.value = false;
    unawaited(turn(forward).catchError((Object _) {}));
  }

  @override
  Future<void> turn(bool forward) async {
    _letGo();
    // Readium would turn a whole chapter of vertical text (B3.4).
    if (_scrollsVertically &&
        await _pagesChannel.invokeMethod<bool>('verticalTurn', forward) ==
            true) {
      return;
    }
    final view = _viewKey.currentContext;
    final choice = tapTurns ? pageTurn() : PageTurn.none;
    if (view != null && !view.mounted) return;
    final slides = turnSlides(view, choice);
    await PageFade.turn(
      view,
      choice,
      () => book.fixed && _columns == 2
          ? _turnSpread(forward)
          : turnReadium(
              _readium,
              _viewKey.currentContext,
              forward: forward,
              animated: slides,
            ),
    );
  }

  @override
  Future<void> toChapterEdge(int position, {required bool end}) async {
    final (first, last) = chapterPages(book, position, pageCount);
    final at = end ? last : first;
    if (!end || book.fixed || _positions.isEmpty) return seek(at);
    // The last position is where the last page or two begin. When the chapter
    // ends with its file, the end of the file is the last page itself.
    final target = _positions[at - 1];
    final next = at < _positions.length ? _positions[at] : null;
    if (next?.href == target.href) return seek(at);
    final fileEnd = Locator(
      href: target.href,
      type: target.type,
      locations: const Locations(progression: 0.99999),
    );
    _letGo();
    if (!await _readium.goToLocator(fileEnd)) {
      throw const AppError('This page could not be opened.');
    }
  }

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
    _letGo();
    final target = _chapter(chapter);
    if (target == null || !await _readium.goToLocator(target)) {
      throw const AppError('This chapter could not be opened.');
    }
  }

  @override
  Future<void> goTo(Json locator) async {
    _letGo();
    final target = Locator.fromJson(locator);
    if (target == null || !await _readium.goToLocator(target)) {
      throw const AppError('This reading position could not be opened.');
    }
  }

  /// The footnote or endnote [target] points to, when it is one (PR-7).
  Future<Footnote?> footnote(String target, {String? from}) =>
      readFootnote(_path, targetHref: target, sourceHref: from);

  PrintPageList _printed = PrintPageList(const [], const []);

  /// The print edition's page numbers, when the EPUB has a page list (PR-5).
  List<String> get printPages => _printed.labels;

  double? _span;

  /// The page being shown, to know which marks are on it (B4.2).
  ShownPage shownPage(Json locator) {
    if (book.fixed) return ShownPage.pages([?locatorPosition(locator)]);
    final start = ((locator['locations'] as Json?)?['progression'] as num? ?? 0)
        .toDouble();
    return ShownPage.text(locatorHref(locator), start, switch (_span) {
      final span? => start + span,
      null => null,
    });
  }

  /// [locator] with the printed page on the screen (B4.3) in place of
  /// Readium's own guess, or of what printed-page.js reported.
  Json _withPrintedPage(Locator locator) {
    final json = locator.toJson();
    final locations = json['locations'];
    if (locations is! Json) return json;
    _span = screenSpan(locations['physicalPage']);
    _ids = screenIds(locations['physicalPage']);
    final page = book.fixed
        ? _printed.ofFile(locator.href)
        : _printed.onScreen(locator.href, locations['physicalPage']);
    return {
      ...json,
      'locations': {
        for (final MapEntry(:key, :value) in locations.entries)
          if (key != 'physicalPage') key: value,
        'physicalPage': ?page,
      },
    };
  }

  Future<void> goToPrintPage(int index) async {
    final link = _publication.pageList[index];
    if (!await _readium.goByLink(link, _publication)) {
      throw const AppError('This page could not be opened.');
    }
  }

  /// Opens a place in the book by its href, with its fragment.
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
      final color = record.value['color'] as String? ?? 'paper';
      final underline = record.value['style'] == 'underline';
      decorations.add(
        ReaderDecoration(
          id: record.id,
          locator: locator,
          style: ReaderDecorationStyle(
            style: underline
                ? DecorationStyle.underline
                : DecorationStyle.highlight,
            tint: underline
                ? highlightLine(colors, color)
                : highlightTint(colors, color),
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
    _letGo();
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
    _settings = _asRead(settings);
    _textScale = textScale;
    _tellTapZones();
    tellAids();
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
    final gutter = _gutter;
    final key = _key(_colors, _settings, _textScale, columns, gutter);
    if (key == _applied) return;
    _applied = key;
    _preferences = paperPreferences(
      _colors,
      _settings,
      _textScale,
      columns,
      fixed: book.fixed,
      boldText: boldText,
      gutter: gutter,
    );
    _layout.value = (_settings, _textScale, columns);
    if (!_ready) return;
    _holdPlace();
    // A slider moves faster than a long chapter is laid out: while one change
    // is made, only the latest waits (B16.8).
    if (_changing != null) return _changing;
    return _changing = () async {
      try {
        EPUBPreferences? sent;
        while (!_closed && !identical(sent, _preferences)) {
          sent = _preferences;
          await _readium.setEPUBPreferences(sent);
        }
      } finally {
        _changing = null;
      }
    }();
  }

  Future<void>? _changing;
  bool _closed = false;

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    controls.removeListener(_turnAtChapterEdge);
    for (final subscription in _subscriptions) {
      await subscription.cancel();
    }
    _settle?.cancel();
    _tellAgain?.cancel();
    _aidAgain?.cancel();
    _layout.dispose();
    dispose();
    await _recordings?.clear();
    if (_opened) await _readium.closePublication();
  }
}
