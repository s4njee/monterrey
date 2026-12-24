import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_readium/flutter_readium.dart'
    show Locator, ReadiumReaderWidget, TextSearchResult;
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

import '../data/api.dart';
import '../data/device_library.dart';
import '../data/dictionaries.dart';
import '../data/frame_log.dart';
import '../data/models.dart';
import '../data/reading_marks.dart';
import '../data/reading_session.dart';
import '../data/reading_settings.dart';
import '../data/reading_sync.dart';
import '../data/streamed_comics.dart';
import '../data/sync_journal.dart';
import '../data/session.dart';
import '../reader/comic_engine.dart';
import '../reader/e_ink_refresh.dart';
import '../reader/page_grid.dart';
import '../reader/epub_check.dart';
import '../reader/epub_engine.dart';
import '../reader/footnotes.dart';
import '../reader/go_to_page.dart';
import '../reader/image_viewer.dart';
import '../reader/jump_back.dart';
import '../reader/lookup.dart';
import '../reader/pdf_crop.dart';
import '../reader/pdf_engine.dart';
import '../reader/read_aloud.dart';
import '../reader/read_aloud_bar.dart';
import '../reader/reader_brightness.dart';
import '../reader/reader_clock.dart';
import '../reader/reader_engine.dart';
import '../reader/reader_keys.dart';
import '../reader/reading_place.dart';
import '../reader/rotation_lock.dart';
import '../reader/reading_aids.dart';
import '../reader/screen_awake.dart';
import '../reader/spreads.dart';
import '../reader/page_mouse.dart';
import '../reader/page_taps.dart';
import '../reader/tap_zones.dart';
import '../theme/paper_theme.dart';
import '../ui/mark_corner.dart';
import '../ui/slow_work.dart';
import 'common.dart';
import 'book_search_sheet.dart';
import 'highlight_editor.dart';
import 'pdf_text_page.dart';
import 'reader_side_panel.dart';
import 'reading_marks_sheet.dart';
import 'reading_settings_sheet.dart';
import 'word_panel.dart';
import '../build_info.dart';

class ReaderPage extends StatefulWidget {
  const ReaderPage({
    super.key,
    required this.session,
    required this.book,
    this.chapter,
    this.startAt,
    this.order = '',
    this.restart = false,
    this.streamComic = false,
    this.streamed,
    this.keep,
  });

  final Session session;
  final Book book;
  final Chapter? chapter;

  /// Opens at this Locator (e.g. a note's passage) instead of the saved position.
  final Json? startAt;

  /// What the book was opened from, for the one after it (B10.2): a decade's or
  /// a reading list's query, or '' for its series.
  final String order;
  final bool restart;
  final bool streamComic;

  /// The pages of a comic in another server's catalog (B13.4), and how to
  /// download it: the copy and whose it is.
  final StreamedPages? streamed;
  final Future<(Session, Book)> Function()? keep;

  /// The book on the screen, if one is being read.
  static Book? get reading => _ReaderPageState._reading?._book;

  @override
  State<ReaderPage> createState() => _ReaderPageState();
}

class _ReaderPageState extends State<ReaderPage> with WidgetsBindingObserver {
  static _ReaderPageState? _reading;
  final _controls = ValueNotifier(true);
  late final _account = session.account;
  late Book _book = widget.book;
  ReaderEngine? _engine;
  Json? _locator;
  Json? _pending;
  Json? _remoteOffer;
  bool _offerBusy = false;
  bool _finishOffered = false;
  bool _finishPrompt = false;
  Timer? _debounce;

  /// Where the reader was before each jump, for "Back to page N" (PR-6).
  final _jumps = JumpBack();
  DateTime _jumpedAt = DateTime(0);

  /// The Back pill shows for a while after a jump, and with the chrome.
  bool _backFresh = false;
  String? _searchJumped;
  Timer? _backTimer;
  int? _dragging;
  Object? _failure;
  String? _notice;
  VoidCallback? _retryNotice;
  bool _started = false;
  bool _closing = false;
  Future<void> _saving = Future.value();

  /// Reading the book aloud (B15.5), once it was asked for.
  ReadAloud? _aloud;
  static const _aloudKey = 'readAloud';

  /// Whether this book can be: a comic is pictures.
  bool _canSpeak(ReaderEngine? engine) =>
      engine is PdfEngine || (engine is EpubEngine && !_closing);

  /// Starts reading aloud from this page, or pauses it, or goes on.
  Future<void> _readAloud(ReaderEngine engine) async {
    if (_aloud case final ReadAloud aloud) return aloud.toggle();
    final deviceLanguage = PlatformDispatcher.instance.locale.toLanguageTag();
    final choices = AloudChoices.saved(
      await session.local.setting('', _aloudKey).catchError((_) => null),
      save: (json) => session.local.setSetting('', _aloudKey, json),
    );
    if (!mounted || _closing || _engine != engine || _aloud != null) return;
    final aloud = switch (engine) {
      final EpubEngine epub => epub.aloud(
        choices: choices,
        deviceLanguage: deviceLanguage,
      ),
      final PdfEngine pdf => pdf.aloud(
        words: (page) async => (await _pdfWords(pdf, page))?.text ?? '',
        choices: choices,
        deviceLanguage: deviceLanguage,
      ),
      _ => null,
    };
    if (aloud == null) return;
    setState(() => _aloud = aloud);
    aloud.addListener(_aloudChanged);
    _controls.value = true;
    await aloud.start();
  }

  void _aloudChanged() {
    if (mounted && !_closing) setState(() {});
  }

  Future<void> _endAloud() async {
    final aloud = _aloud;
    if (aloud == null) return;
    _aloud = null;
    aloud.removeListener(_aloudChanged);
    if (aloud.on) await aloud.stop();
    aloud.dispose();
  }

  Session get session => widget.session;
  int get _position => locatorPosition(_locator) ?? 1;

  // The app theme decides the page only when the page theme is Auto.
  bool get _appNight => Theme.of(context).brightness == Brightness.dark;

  // The context inside the reader's page-palette Theme. Helpers and sheets use
  // it so the footer, prompts and panels follow Sepia/Dusk pages too.
  BuildContext? _themedContext;
  BuildContext get _ctx {
    final themed = _themedContext;
    return themed != null && themed.mounted ? themed : context;
  }

  bool get _highContrast => MediaQuery.highContrastOf(context);

  /// The system text scale (Dynamic Type, Android font size): the text size
  /// until the reader picks one (backlog R2.1).
  double get _textScale => MediaQuery.textScalerOf(context).scale(1);
  PaperColors get _readerColors => session.readingNow.palette(
    night: _appNight,
    highContrast: _highContrast,
    accent: session.accent,
  );
  ReadingSettings? _appliedReading;
  bool? _appliedBold;

  /// Whether books are drawn bolder: the system's Bold Text, unless the reader
  /// turned following it off (B3.2).
  bool get _boldText =>
      MediaQuery.boldTextOf(context) && session.followBoldText;

  /// The panel beside the page on a wide screen, if one is open (R1.1,
  /// TAB-9). One at a time.
  _Panel? _panel;

  /// The reader's keys (B5.1): the page takes them unless something in it, the
  /// panel or a text field, has the keyboard.
  final _keys = FocusScopeNode(debugLabel: 'reader');
  final _panelKeys = FocusScopeNode(debugLabel: 'reader panel');
  final _systemShortcuts = SystemShortcuts();
  DateTime _repeatedAt = DateTime(0);

  /// The tab Contents, Bookmarks or Notes opens on.
  ReadingMarksTab? _marksTab;

  /// The last search, so the search panel opens on it again, and how many
  /// times a search for selected text has started it afresh.
  String _searchQuery = '';
  int _searchStarts = 0;

  /// Page turns, counted for e-ink screens (B12.7).
  final _turns = ValueNotifier(0);

  /// Whether the tap zones are showing, the first time a book opens on a
  /// tablet (TAB-1).
  bool _tapHint = false;
  static const _tapHintKey = 'tapZonesShown';

  /// Keeps the screen on while reading, in every format (TAB-5).
  final _awake = ScreenAwake();

  /// The orientation this book is held in, if locked (TAB-6), and the one
  /// asked of the system now (null: free).
  HeldOrientation? _held;
  HeldOrientation? _heldApplied;

  /// Whether the system would honour a lock here; asked once.
  static Future<bool>? _lockWorks;
  bool _canHold = false;

  /// The reader's own brightness (TAB-7).
  final _brightness = ReaderBrightness();

  /// What the reader shows from the device settings, to rebuild when one
  /// changes (TAB-7, TAB-8).
  Record? _deviceLooks;

  Record get _looksNow =>
      (session.readerClock, _brightnessValue, session.readerFooter, _aidsNow);

  /// The ruler, scrolling and page turns this device has (B3.11, B3.12).
  Record get _aidsNow => (
    session.rulerLines,
    session.autoScroll,
    session.scrollSpeed,
    session.pageTurn,
    session.epubTurn,
    session.eInk,
  );
  bool _bookmarkBusy = false;
  List<ReadingMark> _marks = const [];
  int _marksRequest = 0;

  /// The book after this one, looked for as the end nears, and whether it was.
  Book? _next;
  bool _nextAsked = false;

  /// Time spent reading, for the reader's statistics (B10.9), saved as it grows.
  final _clock = SessionClock(newReadingMarkId);
  DateTime _clockSaved = DateTime.now();

  // Reading-speed sampling: the page and time of the last forward page turn.
  int? _samplePosition;
  DateTime? _sampleAt;

  @override
  void initState() {
    super.initState();
    unawaited(session.refreshColorNames());
    _reading = this;
    WidgetsBinding.instance.addObserver(this);
    _controls.addListener(_updateSystemBars);
    session.readingBook(widget.book.id, true);
    FrameLog.instance.entered(_frames);
    session.syncUpdates.addListener(_refreshHighlights);
    session.readingMarksUpdates.addListener(_refreshBookmarks);
    session.addListener(_sessionChanged);
    FocusManager.instance.addListener(_listShortcuts);
    unawaited(_refreshBookmarks());
    unawaited(
      (_lockWorks ??= rotationLockWorks()).then((works) {
        if (mounted && works) setState(() => _canHold = true);
      }),
    );
  }

  // Settings can change from the sheet or arrive from another device.
  void _sessionChanged() {
    if (!mounted || _closing) return;
    if (session.readingNow == _appliedReading && _boldText == _appliedBold) {
      if (_looksNow != _deviceLooks) {
        setState(() {});
        if (_engine case final EpubEngine engine) engine.tellAids();
      }
      return;
    }
    setState(() {});
    _applyPreferences();
  }

  /// The brightness set for the page theme in use, or null for the system's.
  double? get _brightnessValue =>
      session.readerBrightness[session.readingNow.shownTheme(night: _appNight)];

  /// Locks or unlocks the rotation for this book, in the orientation the
  /// tablet is in now (TAB-6).
  Future<void> _toggleRotation() async {
    final held = _held == null
        ? HeldOrientation.of(MediaQuery.orientationOf(_ctx))
        : null;
    setState(() => _held = held);
    try {
      await session.local.setSetting(
        _account,
        'book.${_book.id}.rotation',
        held?.name ?? '',
      );
    } catch (_) {
      if (mounted) {
        setState(() => _notice = 'Could not save the rotation lock.');
      }
    }
  }

  /// Asks the system for the held orientation while the app has the whole
  /// screen; in a window the window decides.
  void _applyRotation(bool canLock, Orientation now) {
    final want = orientationToAsk(
      _held,
      now,
      canLock: canLock,
      keepsCurrentOnly: Platform.isIOS,
    );
    if (want == _heldApplied) return;
    _heldApplied = want;
    unawaited(holdOrientation(want).catchError((Object _) {}));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_started) {
      _started = true;
      unawaited(_open());
    } else {
      _updateSystemBars(); // the window may have been split, or made whole
      _applyPreferences();
    }
  }

  Future<void> _open() async {
    if (_failure != null) setState(() => _failure = null);
    final previous = _engine;
    if (previous != null) {
      await _endAloud().catchError((Object _) {});
      setState(() => _engine = null);
      await WidgetsBinding.instance.endOfFrame;
      await previous.close().catchError((Object _) {});
    }
    ReaderEngine? opening;
    try {
      final needsDetail = _book.file.isEmpty;
      final book = needsDetail ? await session.detail(_book) : _book;
      final streaming =
          widget.streamed != null ||
          (widget.streamComic && !session.downloaded(book));
      var ready = streaming ? book : await session.downloadBook(book);
      if (!mounted || _closing) return;
      if (widget.startAt case final Json start) {
        ready = ready.withState({'locator': start});
      } else if (!widget.restart && widget.chapter == null) {
        // A book read here opens at once, and another device's place is
        // offered when the server gives it (B16.7).
        final asked = session.readingResume(ready);
        final here = session.resumeHere(ready);
        if (here != null) unawaited(asked.then(_offerLate, onError: (_) {}));
        final resume = here ?? await asked;
        if (!mounted || _closing) return;
        _remoteOffer = resume.offer;
        ready = ready.withState(resume.initial);
      }
      final file = streaming ? null : session.local.download(_account, ready);
      if (ready.comic) {
        final prefix = 'comic.${ready.id}';
        final pages = await session.local.setting(_account, '$prefix.pages');
        final legacy = await session.local.setting(_account, '$prefix.layout');
        final direction = await session.local.setting(
          _account,
          '$prefix.direction',
        );
        final background = await session.local.setting(
          _account,
          '$prefix.background',
        );
        final trim = await session.local.setting(_account, '$prefix.trim');
        final fit = await session.local.setting(_account, '$prefix.fit');
        final shifts = await session.local.setting(_account, '$prefix.shifts');
        final wide = await session.local.setting(_account, '$prefix.wide');
        final strip = await session.local.setting(_account, '$prefix.strip');
        final look = await session.local.setting(_account, '$prefix.look');
        final panelMode = await session.local.setting(
          _account,
          '$prefix.panels',
        );
        // A direction chosen for one volume covers its series (B8.5).
        final seriesKey = comicSeriesKey(ready);
        final seriesDirection = seriesKey == null
            ? null
            : await session.local.setting(_account, seriesKey);
        var chosen = comicDirection(direction, seriesDirection);
        // So do its layout and fit, for a volume not yet given its own (B8.1).
        final seriesPages = seriesKey == null || pages != null
            ? null
            : await session.local.setting(_account, '$seriesKey.pages');
        final seriesFit = seriesKey == null || fit != null
            ? null
            : await session.local.setting(_account, '$seriesKey.fit');
        final opensWith = comicOpening(
          pages: pages,
          legacy: legacy,
          fit: fit,
          seriesPages: seriesPages,
          seriesFit: seriesFit,
        );
        Future<void> rememberForSeries(String key, String value) async {
          if (seriesKey != null) {
            await session.local.setSetting(_account, '$seriesKey.$key', value);
          }
        }

        if (!mounted || _closing) return;
        final engine = ComicEngine(
          book: ready,
          controls: _controls,
          changed: _changed,
          streaming: streaming,
          pageTurn: () => session.pageTurn,
          tapZones: () => session.tapZones,
          preferencesChanged: (layout, direction) async {
            try {
              await session.local.setSetting(
                _account,
                '$prefix.pages',
                layout.name,
              );
              await rememberForSeries('pages', layout.name);
              await session.local.setSetting(
                _account,
                '$prefix.direction',
                direction.name,
              );
              if (seriesKey != null && direction != chosen) {
                chosen = direction;
                await session.local.setSetting(
                  _account,
                  seriesKey,
                  direction == ComicDirection.publication ? '' : direction.name,
                );
              }
            } catch (_) {
              if (mounted) {
                setState(() => _notice = 'Could not save the comic settings.');
              }
            }
          },
          layout: opensWith.$1,
          direction: chosen,
          fit: opensWith.$2,
          shifts: {
            for (final page in (shifts ?? '').split(',')) ?int.tryParse(page),
          },
          wide: WidePages.saved(wide),
          strip: stripWidths.contains(int.tryParse(strip ?? ''))
              ? int.parse(strip!)
              : null,
          look: PageLook.parse(look),
          panelMode: panelMode == 'true',
          panelModeChanged: (on) async {
            try {
              await session.local.setSetting(_account, '$prefix.panels', '$on');
            } catch (_) {
              if (mounted) {
                setState(() => _notice = 'Could not save the comic settings.');
              }
            }
          },
          lookChanged: (look) async {
            try {
              await session.local.setSetting(
                _account,
                '$prefix.look',
                look.saved(),
              );
            } catch (_) {
              if (mounted) {
                setState(() => _notice = 'Could not save the comic settings.');
              }
            }
          },
          stripChanged: (strip) async {
            try {
              await session.local.setSetting(
                _account,
                '$prefix.strip',
                '$strip',
              );
            } catch (_) {
              if (mounted) {
                setState(() => _notice = 'Could not save the comic settings.');
              }
            }
          },
          spreadsChanged: (shifts, wide) async {
            try {
              await session.local.setSetting(
                _account,
                '$prefix.shifts',
                (shifts.toList()..sort()).join(','),
              );
              await session.local.setSetting(
                _account,
                '$prefix.wide',
                wide.name,
              );
            } catch (_) {
              if (mounted) {
                setState(() => _notice = 'Could not save the comic settings.');
              }
            }
          },
          fitChanged: (fit) async {
            try {
              await session.local.setSetting(_account, '$prefix.fit', fit.name);
              await rememberForSeries('fit', fit.name);
            } catch (_) {
              if (mounted) {
                setState(() => _notice = 'Could not save the comic settings.');
              }
            }
          },
          background: ComicBackground.saved(background),
          trim: trim == 'true',
          framingChanged: (background, trim) async {
            try {
              await session.local.setSetting(
                _account,
                '$prefix.background',
                background.name,
              );
              await session.local.setSetting(_account, '$prefix.trim', '$trim');
            } catch (_) {
              if (mounted) {
                setState(() => _notice = 'Could not save the comic settings.');
              }
            }
          },
        );
        opening = engine;
        await engine.open(
          file: file,
          api: session.api,
          streamed: widget.streamed,
          restart: widget.restart,
        );
      } else if (ready.pdf) {
        final key = 'pdf.${ready.id}.layout';
        final layout = await session.local.setting(_account, key);
        final fitKey = 'pdf.${ready.id}.fit';
        final fit = await session.local.setting(_account, fitKey);
        final cropKey = 'pdf.${ready.id}.crop';
        final crop = await session.local.setting(_account, cropKey);
        if (!mounted || _closing) return;
        final engine = PdfEngine(
          book: ready,
          controls: _controls,
          changed: _changed,
          failed: _readerFailed,
          layout: PdfPageLayout.values.firstWhere(
            (value) => value.name == layout,
            orElse: () => PdfPageLayout.paginated,
          ),
          pageTurn: () => session.pageTurn,
          tapZones: () => session.tapZones,
          fit: PdfPageFit.values.asNameMap()[fit] ?? PdfPageFit.page,
          selected: _selection,
          highlightTapped: _highlightTapped,
          ownLookUp:
              Platform.isIOS &&
              (Dictionaries.instance.kept.isNotEmpty || session.keepWords),
          crop: _savedCrop(crop),
          cropChanged: (crop) async {
            try {
              await session.local.setSetting(
                _account,
                cropKey,
                jsonEncode(crop.toJson()),
              );
            } catch (_) {
              if (mounted) {
                setState(() => _notice = 'Could not save the PDF settings.');
              }
            }
          },
          fitChanged: (fit) async {
            try {
              await session.local.setSetting(_account, fitKey, fit.name);
            } catch (_) {
              if (mounted) {
                setState(() => _notice = 'Could not save the PDF settings.');
              }
            }
          },
          layoutChanged: (layout) async {
            try {
              await session.local.setSetting(_account, key, layout.name);
            } catch (_) {
              if (mounted) {
                setState(() => _notice = 'Could not save the PDF settings.');
              }
            }
          },
        );
        opening = engine;
        await engine.preferences(_readerColors, session.readingNow, _textScale);
        await engine.open(file!, widget.chapter, widget.restart);
        await engine.setHighlights(session.highlights(ready.id));
      } else {
        if (file != null && await epubProtected(file.path)) {
          throw const AppError(protectedMessage);
        }
        if (!mounted || _closing) return;
        const key = 'epub.pages';
        final pages = await session.local.setting(_account, key);
        if (!mounted || _closing) return;
        final engine = EpubEngine(
          book: ready,
          controls: _controls,
          changed: _changed,
          failed: _readerFailed,
          selected: _selection,
          highlightTapped: _highlightTapped,
          linked: _linked,
          imageTapped: _imageTapped,
          drawingTapped: _drawingTapped,
          textStepped: (larger) => _stepText(larger ? 1 : -1),
          tapZones: () => session.tapZones,
          pageTurn: () => session.eInk ? PageTurn.none : session.epubTurn,
          rulerLines: () => session.rulerLines,
          pages: PageChoice.values.asNameMap()[pages] ?? PageChoice.auto,
          pagesChanged: (pages) async {
            try {
              await session.local.setSetting(_account, key, pages.name);
            } catch (_) {
              if (mounted) {
                setState(() => _notice = 'Could not save the page setting.');
              }
            }
          },
        );
        opening = engine;
        engine.boldText = _appliedBold = _boldText;
        engine.ownLookUp =
            Platform.isIOS &&
            (Dictionaries.instance.kept.isNotEmpty || session.keepWords);
        await engine.open(
          file!,
          _readerColors,
          session.readingNow,
          _textScale,
          MediaQuery.sizeOf(context),
          widget.chapter,
          widget.restart,
        );
        await engine.setHighlights(session.highlights(ready.id), _readerColors);
      }
      final held = HeldOrientation.saved(
        await session.local.setting(_account, 'book.${ready.id}.rotation'),
      );
      if (!mounted || _closing) {
        await opening.close();
        return;
      }
      setState(() {
        _held = held;
        _book = ready;
        _locator = widget.restart || widget.chapter != null
            ? null
            : ready.locator;
        _engine = opening;
      });
      if (opening is ComicEngine) {
        opening.report();
        // Bookmarks that came before the comic opened get their pictures.
        unawaited(_refreshBookmarks());
      }
      _awake.activity();
      _listShortcuts();
      // After a moment: a book whose pages bring the app down isn't opened
      // again at the next start.
      _staying?.cancel();
      _staying = Timer(const Duration(seconds: 5), () {
        unawaited(
          session
              .keepOpen(
                _account,
                ready,
                order: widget.order,
                stream: widget.streamComic,
              )
              .catchError((Object _) {}),
        );
      });
      unawaited(_brightness.open());
      unawaited(_showTapHint(opening));
      final openedBook = ready;
      unawaited(
        session.markOpened(openedBook).catchError((Object _) {
          if (mounted) {
            setState(() => _notice = 'Could not save your reading activity.');
          }
        }),
      );
    } catch (error, stack) {
      await opening?.close().catchError((Object _) {});
      _readerFailed(error, stack);
    }
  }

  void _offerLate(ReadingResume resume) {
    if (resume.offer == null || _remoteOffer != null) return;
    if (!mounted || _closing || _failure != null) return;
    setState(() => _remoteOffer = resume.offer);
  }

  /// Shows where taps go once on this device, on a tablet, in a book whose
  /// pages turn on a tap.
  Future<void> _showTapHint(ReaderEngine engine) async {
    if (!engine.tapTurns ||
        session.tapZones == TapZones.off ||
        MediaQuery.sizeOf(context).shortestSide <
            PaperLayout.compactBreakpoint) {
      return;
    }
    final shown = await session.local
        .setting('', _tapHintKey)
        .catchError((Object _) => 'true');
    if (shown == 'true') return;
    // Not over Readium's loading spinner: once the page is there.
    await engine.shown.timeout(const Duration(seconds: 30), onTimeout: () {});
    await Future<void>.delayed(const Duration(milliseconds: 400));
    if (!mounted || _closing || _engine != engine || _failure != null) return;
    setState(() => _tapHint = true);
    unawaited(
      session.local.setSetting('', _tapHintKey, 'true').catchError((_) {}),
    );
  }

  void _readerFailed(Object error, [StackTrace? stack]) {
    // In the device log and a small file in the app's Documents, with the real
    // cause: release builds show only a generic message.
    debugPrint('Monterrey: book ${_book.id} failed to open: $error');
    unawaited(_logFailure(error, stack).catchError((Object _) {}));
    if (mounted && !_closing) {
      _controls.value = true;
      setState(() => _failure = error);
    }
  }

  /// The page as a screen reader finds it: named by its number, and turned by
  /// swiping up and down on it (B15.1). A comic's page is only a picture; a
  /// book's own text is read inside it.
  Widget _pageArea(ReaderEngine engine) {
    final total = engine.pageCount;
    void turn(bool forward) =>
        _command(forward ? ReaderCommand.forward : ReaderCommand.back);
    return Semantics(
      container: true,
      explicitChildNodes: true,
      excludeSemantics: engine is ComicEngine,
      label: total > 0
          ? turnedTo(_position.clamp(1, total), total)
          : 'Opening book',
      onIncrease: () => turn(true),
      onDecrease: () => turn(false),
      onTap: engine is ComicEngine
          ? () => _command(ReaderCommand.controls)
          : null,
      onTapHint: engine is ComicEngine ? 'show or hide the controls' : null,
      child: _view(engine),
    );
  }

  /// The engine's page, made once: a page number or a prompt that changes here
  /// doesn't build the page again in the middle of a turn (B16.5). It listens
  /// for what changes it.
  (ReaderEngine, Widget)? _pages;
  Widget _view(ReaderEngine engine) {
    final made = _pages;
    if (made != null && identical(made.$1, engine)) return made.$2;
    final view = engine.view();
    _pages = (engine, view);
    return view;
  }

  @override
  void didHaveMemoryPressure() {
    _engine?.freeMemory();
    _pdfThumbs.clear();
  }

  /// The screen's name in the log of frame times (B16.2).
  late final _frames = 'Reader (${widget.book.format})';

  Timer? _staying;

  /// Leaves the book, unless the next one has opened over it.
  Future<void> _leave() async {
    if (session.bookOpen) return;
    await session.keepOpen(_account, null);
  }

  SystemUiMode? _bars;

  /// Whether a screen reader is on: the controls stay, because a tap on the
  /// page that brings them back is not something it can find (B15.1).
  bool get _spoken => MediaQuery.accessibleNavigationOf(context);

  /// Says where a turn led. With the page number alone, two turns in a row
  /// inside one long page would sound as if nothing had happened.
  void _sayPlace(Json? before, Json now) {
    final page = locatorPosition(now), total = _engine?.pageCount ?? 0;
    if (page == null || total <= 0) return;
    final through = ((now['locations'] as Json?)?['progression'] as num?)
        ?.toDouble();
    unawaited(
      SemanticsService.sendAnnouncement(
        View.of(context),
        turnedTo(
          page.clamp(1, total),
          total,
          chapterProgress: page == locatorPosition(before) ? through : null,
        ),
        Directionality.of(context),
      ),
    );
  }

  void _updateSystemBars() {
    // A split window can't hide the system's bars (B5.6). Asked to, Android
    // keeps the page out from under them and leaves white bands.
    final split = Platform.isAndroid && !fillsScreen(context);
    final mode = _controls.value || split || _spoken
        ? SystemUiMode.edgeToEdge
        : SystemUiMode.immersiveSticky;
    if (mode == _bars) return;
    _bars = mode;
    unawaited(SystemChrome.setEnabledSystemUIMode(mode));
  }

  /// A change of settings that a long chapter takes a while over (B16.8).
  final _applying = SlowWork();

  void _applyPreferences() {
    _refreshHighlights();
    _appliedReading = session.readingNow;
    _appliedBold = _boldText;
    if (_engine case final EpubEngine engine) engine.boldText = _appliedBold!;
    final engine = _engine;
    if (engine == null) return;
    unawaited(
      _applying
          .watch(
            engine.preferences(_readerColors, session.readingNow, _textScale),
          )
          .catchError((Object _) {
            if (mounted) {
              setState(() => _notice = 'Could not apply the reading settings.');
            }
          }),
    );
  }

  static PdfCrop? _savedCrop(String? saved) {
    if (saved == null) return null;
    try {
      return PdfCrop.parse(jsonDecode(saved));
    } on FormatException {
      return null;
    }
  }

  void _refreshHighlights() {
    final engine = _engine;
    if (!mounted || _closing) return;
    if (engine is EpubEngine) {
      unawaited(
        engine.setHighlights(session.highlights(_book.id), _readerColors),
      );
    } else if (engine is PdfEngine) {
      unawaited(engine.setHighlights(session.highlights(_book.id)));
    }
  }

  Future<void> _selection(String action, Json locator, String? text) async {
    if (!mounted || _closing || session.account != _account) return;
    final quote = highlightQuote(locator);
    final selected = quote.isEmpty ? text ?? '' : quote;
    if (selected.trim().isEmpty) return;
    // What was selected is known now: it shouldn't stay marked under whatever
    // opens over the page (B4.6). iOS lets go of it by itself.
    if (Platform.isAndroid) unawaited(clearSelectionOnAndroid());
    if (action == 'copy') {
      await Clipboard.setData(ClipboardData(text: selected));
      return;
    }
    if (_engine case final engine?
        when action == 'search' && _searchFor(engine) != null) {
      final query = selected.replaceAll(RegExp(r'\s+'), ' ').trim();
      await _search(
        engine,
        query.length > 100 ? query.substring(0, 100) : query,
      );
      return;
    }
    if (action == 'lookup') {
      await _lookUp(selected, locator);
      return;
    }
    if (action == 'translate') {
      await _translate(selected);
      return;
    }
    if (!const {'quote', 'note', 'pencil'}.contains(action)) return;
    final anchor = passageLocator(locator, selected);
    final existing = session.highlights(_book.id).where((item) {
      final saved = item.value['locator'];
      return saved is Json && samePassage(saved, anchor);
    }).firstOrNull;
    if (action == 'pencil') {
      if (existing == null) await _pencilled(anchor);
      return;
    }
    if (action == 'quote' && existing != null) {
      ScaffoldMessenger.of(_ctx)
          .showSnackBar(const SnackBar(content: Text('Quote already saved.')));
      return;
    }
    await _saveHighlight(
      anchor,
      edit: action == 'note',
      noteOnly: action == 'note',
      record: existing,
    );
  }

  /// Saves what a pencil was dragged over at once (B7.5), and offers to undo
  /// it: the drag may have been meant for the page.
  Future<void> _pencilled(Json locator) async {
    final id = newReadingMarkId();
    Future<void> save(Json data, {int after = 0}) => session.saveHighlight(
      _book,
      id,
      data,
      after: after,
      accountKey: _account,
    );
    try {
      await save({'locator': locator, 'color': 'paper', 'note': ''});
      if (!mounted || _closing) return;
      ScaffoldMessenger.of(_ctx)
        ..clearSnackBars()
        ..showSnackBar(
          SnackBar(
            content: const Text('Highlighted.'),
            persist: false,
            action: SnackBarAction(
              label: 'Undo',
              onPressed: () => unawaited(
                save(
                  {'deleted': true},
                  after: DateTime.now().millisecondsSinceEpoch,
                ).catchError((Object _) {
                  if (mounted && !_closing) {
                    setState(() => _notice = 'Could not undo this highlight.');
                  }
                }),
              ),
            ),
          ),
        );
    } catch (_) {
      if (mounted && !_closing) {
        setState(() => _notice = 'Could not save this highlight.');
      }
    }
  }

  Future<void> _highlightTapped(String id) async {
    if (!mounted || _closing || session.account != _account) return;
    final record = session
        .highlights(_book.id)
        .where((item) => item.id == id)
        .firstOrNull;
    if (record != null) {
      await _saveHighlight(
        record.value['locator'] as Json,
        edit: true,
        record: record,
      );
    }
  }

  Future<void> _saveHighlight(
    Json locator, {
    required bool edit,
    bool noteOnly = false,
    SyncRecord? record,
  }) async {
    if (!mounted || _closing) return;
    try {
      final data = edit
          ? await editHighlight(
              _ctx,
              locator: locator,
              record: record,
              noteOnly: noteOnly,
              colorNames: session.colorNames,
            )
          : {'locator': locator, 'color': 'paper', 'note': ''};
      if (data != null && mounted && !_closing) {
        await session.saveHighlight(
          _book,
          record?.id ?? newReadingMarkId(),
          data,
          after: record?.updatedAt ?? 0,
          accountKey: _account,
        );
        if (!edit && mounted) {
          ScaffoldMessenger.of(_ctx)
              .showSnackBar(const SnackBar(content: Text('Quote saved.')));
        }
      }
    } catch (_) {
      if (mounted && !_closing) {
        setState(
          () => _notice = 'Could not save this ${noteOnly ? 'note' : 'quote'}.',
        );
      }
    }
  }

  void _changed(Json locator) {
    if (!mounted || _closing || _failure != null) return;
    _sampleReadingSpeed(locatorPosition(locator));
    _timeReading(locatorPosition(locator));
    _lookAhead(locator);
    final before = _locator;
    final moved =
        !sameReadingPage(before, locator) ||
        (before?['locations'] as Json?)?['progression'] !=
            (locator['locations'] as Json?)?['progression'];
    if (moved) _awake.activity();
    if (moved) _undoImageTurn(before, locator);
    if (moved && before != null) _turns.value++;
    if (moved && before != null && _spoken) _sayPlace(before, locator);
    // Back to a place by turning pages: it isn't offered any more. Not while
    // a jump is still landing, when Readium can report the old page once.
    if (DateTime.now().difference(_jumpedAt) > const Duration(seconds: 2)) {
      _jumps.arrived(locator);
    }
    setState(() {
      _locator = locator;
      if (moved &&
          !_finishOffered &&
          _engine != null &&
          _engine!.pageCount > 0 &&
          _position >= _engine!.pageCount &&
          _remoteOffer == null) {
        _finishOffered = true;
        _finishPrompt = true;
      }
    });
    // An initial position or page turn must not overwrite an undecided
    // position from another device.
    if (!moved || _remoteOffer != null || _offerBusy) return;
    _pending = locator;
    _saveSoon();
  }

  /// Fingers on the page.
  int _touching = 0;

  /// Saves the place once the page has settled: writing it, and sending it,
  /// never share a frame with a turn (B16.5). Leaving the book or the app
  /// saves it at once.
  void _saveSoon() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 600), () {
      if (_touching > 0 || (_engine?.turning ?? false)) {
        _saveSoon();
      } else {
        _flush();
      }
    });
  }

  static double _seconds(DateTime time) => time.millisecondsSinceEpoch / 1000;

  void _timeReading(int? position) {
    final now = DateTime.now();
    if (position == _samplePage) return;
    _samplePage = position;
    _clock.turn(localDay(now), _seconds(now), position);
    if (now.difference(_clockSaved) >= const Duration(minutes: 1)) _saveTime();
  }

  int? _samplePage;

  /// The time away from the book, or after it's closed, doesn't count.
  void _stopTiming() {
    final now = DateTime.now();
    _clock.pause(localDay(now), _seconds(now));
    _samplePage = null;
    _saveTime();
  }

  void _saveTime() {
    _clockSaved = DateTime.now();
    final sittings = [..._clock.sittings];
    // A day that's over won't grow any more.
    if (sittings.length > 1) {
      _clock.sittings.removeRange(0, sittings.length - 1);
    }
    for (final sitting in sittings) {
      unawaited(
        session
            .saveSitting(_account, _book.id, sitting)
            .catchError((Object _) {}),
      );
    }
  }

  /// Three quarters of the way through, finds the next book and has it come
  /// down on Wi-Fi (B10.2).
  void _lookAhead(Json locator) {
    final count = _engine?.pageCount ?? _book.pageCount;
    final at = locatorPosition(locator);
    if (_nextAsked || at == null || count <= 0 || at / count < 0.75) return;
    _nextAsked = true;
    unawaited(() async {
      try {
        final next = await session.nextBook(_book, widget.order);
        if (!mounted || _closing) return;
        setState(() => _next = next);
        await session.prepareNext(_book, widget.order);
      } catch (_) {
        // Nothing is offered, or it's downloaded when it's opened.
      }
    }());
  }

  /// Marks this book as finished and opens the next, without going back to the
  /// library.
  Future<void> _readNext(Book next) async {
    await _markFinished();
    if (!mounted || _finishPrompt) return; // it said why
    unawaited(
      Navigator.of(context).pushReplacement(
        MaterialPageRoute<void>(
          builder: (_) => ReaderPage(
            session: session,
            book: next,
            order: widget.order,
            restart: next.status == 'finished',
            streamComic: next.comic && !session.downloaded(next),
          ),
        ),
      ),
    );
  }

  /// A forward turn of one to three pages after a few seconds is reading; the
  /// words on those pages over the time spent is a reading-speed sample.
  /// Jumps, back turns and long pauses only restart the clock.
  void _sampleReadingSpeed(int? position) {
    if (position == null || _book.countsPages) return;
    final now = DateTime.now();
    final last = _samplePosition;
    final at = _sampleAt;
    if (last != null && at != null && position > last && position - last <= 3) {
      session.recordReading(
        words: (position - last) * _book.wordsPerPosition,
        seconds: now.difference(at).inMilliseconds / 1000,
      );
    }
    if (position != last) {
      _samplePosition = position;
      _sampleAt = now;
    }
  }

  void _flush({int after = 0}) {
    _debounce?.cancel();
    final locator = _pending;
    if (locator == null) return;
    _pending = null;
    final progress =
        ((locator['locations'] as Json?)?['totalProgression'] as num?)
            ?.toDouble() ??
        (_book.pageCount > 0
            ? (locatorPosition(locator) ?? 0) / _book.pageCount
            : 0.0);
    final bookId = _book.id;
    _saving = _saving
        .then(
          (_) => session.savePosition(
            _account,
            bookId,
            locator,
            progress.clamp(0, 1),
            after: after,
          ),
        )
        .catchError((Object _) {
          if (mounted && !_closing) {
            setState(() => _notice = 'Could not save your current page.');
          }
        });
  }

  bool _keeping = false;

  /// Downloads a catalog's comic and reads on in the copy, at the same page and
  /// shown the same way.
  Future<void> _keepStreamed() async {
    if (_keeping) return;
    setState(() {
      _keeping = true;
      _notice = null;
    });
    try {
      final (to, book) = await widget.keep!();
      _flush();
      await _saving;
      if (_locator case final Json locator) {
        final page = locatorPosition(locator) ?? 1;
        await to.savePosition(
          to.account,
          book.id,
          locator,
          (page / book.pageCount).clamp(0, 1),
        );
      }
      final chosen = await session.local.bookSettings(_account, _book.id);
      for (final MapEntry(:key, :value) in chosen.entries) {
        final name = key.replaceAll(_book.id, book.id);
        if (await to.local.setting(to.account, name) == null) {
          await to.local.setSetting(to.account, name, value);
        }
      }
      if (!mounted) return;
      unawaited(
        Navigator.of(context).pushReplacement(
          MaterialPageRoute<void>(
            builder: (_) =>
                ReaderPage(session: to, book: to.withLocalState(book)),
          ),
        ),
      );
    } catch (error) {
      if (!mounted) return;
      _controls.value = true;
      setState(() {
        _keeping = false;
        _notice = errorMessage(error, 'The comic couldn’t be downloaded.');
      });
    }
  }

  void _flushAndSync() {
    _flush();
    unawaited(_saving.then((_) => session.syncNow(flushProgress: true)));
  }

  Future<void> _resolveOffer(bool jump) async {
    final offer = _remoteOffer;
    final engine = _engine;
    if (offer == null || engine == null || _offerBusy) return;
    setState(() => _offerBusy = true);
    try {
      if (jump) {
        final target = offer['locator'] as Json;
        _left(_locator);
        await engine.goTo(target);
        await session.rememberRemote(_account, _book.id, offer);
        if (mounted) setState(() => _locator = target);
      } else {
        _pending = _locator ?? _book.locator;
        _flush(after: offer['progressUpdatedAt'] as int? ?? 0);
        await _saving;
      }
      if (mounted) setState(() => _remoteOffer = null);
    } catch (error) {
      if (mounted) {
        setState(
          () => _notice = errorMessage(
            error,
            'Could not restore this reading position.',
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _offerBusy = false);
    }
  }

  Future<void> _markFinished() async {
    try {
      await session.setStatus(_book, 'finished');
      if (mounted) setState(() => _finishPrompt = false);
    } catch (_) {
      if (mounted) {
        setState(() => _notice = 'Could not mark this book as finished.');
      }
    }
  }

  String _resumeMessage(Json offer) {
    final page = locatorPosition(offer['locator'] as Json);
    final device = offer['deviceName'] as String?;
    final from = device == null || device.isEmpty ? 'another device' : device;
    final at = offer['progressUpdatedAt'] as int? ?? 0;
    final elapsed = DateTime.now().difference(
      DateTime.fromMillisecondsSinceEpoch(at),
    );
    final when = elapsed.inMinutes < 1
        ? 'just now'
        : elapsed.inHours < 1
        ? '${elapsed.inMinutes} min ago'
        : elapsed.inDays < 1
        ? '${elapsed.inHours}h ago'
        : '${elapsed.inDays}d ago';
    return page == null
        ? 'Continue from $from ($when)?'
        : 'Continue from page $page ($from, $when)?';
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive) {
      _stopTiming();
      _flushAndSync();
    }
    // In the background the screen may sleep at once; back in front, the
    // timeout starts again.
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused) {
      _awake.release();
    } else if (state == AppLifecycleState.resumed && _engine != null) {
      _awake.activity();
      _timeReading(locatorPosition(_locator));
    }
  }

  @override
  void dispose() {
    _closing = true;
    if (_reading == this) _reading = null;
    _awake.close();
    _brightness.close();
    if (_heldApplied != null) unawaited(holdOrientation(null));
    _stopTiming();
    _flushAndSync();
    _staying?.cancel();
    session.readingBook(widget.book.id, false);
    FrameLog.instance.left(_frames);
    unawaited(_leave().catchError((Object _) {}));
    session.syncUpdates.removeListener(_refreshHighlights);
    session.readingMarksUpdates.removeListener(_refreshBookmarks);
    session.removeListener(_sessionChanged);
    _applying.dispose();
    WidgetsBinding.instance.removeObserver(this);
    _backTimer?.cancel();
    FocusManager.instance.removeListener(_listShortcuts);
    unawaited(_systemShortcuts.clear());
    _keys.dispose();
    _turns.dispose();
    _panelKeys.dispose();
    _controls.removeListener(_updateSystemBars);
    _sizeTimer?.cancel();
    _controls.dispose();
    unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
    final engine = _engine;
    unawaited(
      _endAloud()
          .catchError((Object _) {})
          .whenComplete(() => engine?.close())
          .catchError((Object _) {}),
    );
    super.dispose();
  }

  /// Remembers where the reader is as a jump leaves it (PR-6).
  void _left(Json? from) {
    if (from == null) return;
    _jumps.left(from);
    _jumpedAt = DateTime.now();
    _backTimer?.cancel();
    _backTimer = Timer(const Duration(seconds: 8), () {
      if (mounted) setState(() => _backFresh = false);
    });
    if (mounted) setState(() => _backFresh = true);
  }

  /// A jump that "Back to page N" can undo.
  Future<void> _jumpFrom(Future<void> Function() action) async {
    _left(_locator);
    await _navigate(action);
  }

  Future<void> _goBack() async {
    final engine = _engine;
    final target = _jumps.take();
    if (engine == null || target == null) return;
    _jumpedAt = DateTime.now();
    setState(() => _backFresh = !_jumps.isEmpty);
    await _navigate(() => engine.goTo(target));
  }

  /// A link in the book: a note opens over the page and the page stays; any
  /// other link is a jump that Back undoes (PR-6, PR-7).
  Future<void> _linked(Json? from, String target) async {
    final engine = _engine;
    if (engine is! EpubEngine || !mounted) return;
    final here = from ?? _locator;
    Footnote? note;
    if (target.contains('#')) {
      note = await engine.footnote(
        target,
        from: here == null ? null : locatorHref(here),
      );
    }
    if (!mounted || _closing) return;
    if (note == null || here == null) {
      _left(here);
      return;
    }
    // Readium has already followed the link: back to the text, under the note.
    _jumpedAt = DateTime.now();
    unawaited(_navigate(() => engine.goTo(here)));
    final open = await showModalBottomSheet<bool>(
      context: _ctx,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (context) => _NoteSheet(note: note!),
    );
    if (open == true && mounted) {
      await _jumpFrom(() => engine.goToHref(target));
    }
  }

  Future<void> _navigate(Future<void> Function() action) async {
    try {
      await action();
    } catch (error) {
      if (mounted) {
        setState(() {
          _notice = errorMessage(error, 'Could not jump to this page.');
          _retryNotice = () => unawaited(_navigate(action));
        });
      }
    }
  }

  Future<void> _report() async {
    final failure = _failure;
    final diagnostic = [
      'Cafe $appVersionLabel',
      'Format: ${_book.format}',
      'Book ID: ${_book.id}',
      'Failure: ${failure.runtimeType}',
      if (failure is AppError) 'Reason: ${failure.message}',
      if (failure is AppError && failure.status != null)
        'HTTP: ${failure.status}',
      if (failure is PlatformException) 'Platform code: ${failure.code}',
      if (failure is PlatformException && failure.message != null)
        'Platform message: ${failure.message}',
      if (failure is! AppError) 'Detail: ${_clip('$failure', 600)}',
    ].join('\n');
    await Clipboard.setData(ClipboardData(text: diagnostic));
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Diagnostic details copied.')),
      );
    }
  }

  /// Appends a failure to Documents/reader-errors.log (kept under ~64 KB), so
  /// it can be retrieved from a device for diagnosis.
  Future<void> _logFailure(Object error, StackTrace? stack) async {
    final dir = await getApplicationDocumentsDirectory();
    final file = File('${dir.path}/reader-errors.log');
    final entry = StringBuffer()
      ..writeln('--- ${DateTime.now().toIso8601String()}')
      ..writeln('book ${_book.id} (${_book.format}) "${_book.title}"')
      ..writeln('${error.runtimeType}: $error');
    if (error is PlatformException) {
      entry
        ..writeln('code: ${error.code}')
        ..writeln('message: ${error.message}')
        ..writeln('details: ${error.details}');
    }
    if (stack != null) entry.writeln(_clip('$stack', 3000));
    var previous = await file.exists() ? await file.readAsString() : '';
    if (previous.length > 60000) {
      previous = previous.substring(previous.length - 30000);
    }
    await file.writeAsString('$previous$entry');
  }

  static String _clip(String text, int max) =>
      text.length <= max ? text : '${text.substring(0, max)}…';

  Future<void> _refreshBookmarks() async {
    final request = ++_marksRequest;
    final book = _book;
    try {
      final marks = await session.readingMarks(_account, book.id);
      if (!mounted || _closing || request != _marksRequest) return;
      final bookmarks = marks.where((m) => m.kind == ReadingMarkKind.bookmark);
      setState(() => _marks = marks);
      unawaited(_keepBookmarkPictures(book, bookmarks.toList()));
    } catch (_) {
      // The marks sheet shows loading errors and offers a retry.
    }
  }

  /// A comic's bookmarks keep a small picture of their page (B8.9), made
  /// from the page as read here, so a downloaded comic has them offline.
  Future<void> _keepBookmarkPictures(
    Book book,
    List<ReadingMark> bookmarks,
  ) async {
    final engine = _engine;
    if (engine is! ComicEngine || !book.comic) return;
    for (final mark in bookmarks) {
      final page = locatorPosition(mark.locator);
      if (page == null || page < 1 || page > engine.pageCount) continue;
      try {
        if (await session.hasBookmarkPicture(book, page)) continue;
        final bytes = await engine.thumbnailBytes(page - 1);
        await session.keepBookmarkPicture(book, page, bytes);
      } catch (_) {
        // The lists fetch it from the server instead.
      }
    }
  }

  Future<void> _toggleBookmark(Json locator) async {
    if (_bookmarkBusy) return;
    setState(() => _bookmarkBusy = true);
    try {
      await session.toggleBookmark(_account, _book, locator, page: _shownPage);
      await _refreshBookmarks();
    } catch (_) {
      if (mounted) setState(() => _notice = 'Could not update this bookmark.');
    } finally {
      if (mounted) setState(() => _bookmarkBusy = false);
    }
  }

  /// What's on the screen, to know which marks are on it (B4.2).
  ShownPage? get _shownPage {
    final locator = _locator;
    if (locator == null) return null;
    return switch (_engine) {
      null => null,
      final EpubEngine epub => epub.shownPage(locator),
      final ComicEngine comic => ShownPage.pages(comic.shownPages),
      _ => ShownPage.pages([_position]),
    };
  }

  /// A top-bar button, marked while its panel is open beside the page.
  Widget _marked(bool open, Widget button) => Semantics(
    selected: open,
    child: DecoratedBox(
      decoration: BoxDecoration(
        color: open ? _ctx.colors.accent.withValues(alpha: 0.14) : null,
        borderRadius: BorderRadius.circular(PaperRadius.control),
      ),
      child: button,
    ),
  );

  /// Opens [panel] beside the page, or closes it if it's open.
  void _togglePanel(_Panel panel) =>
      _panel == panel ? _closePanel() : setState(() => _panel = panel);

  void _closePanel() {
    setState(() => _panel = null);
    // The page has the keys again.
    if (_panelKeys.hasFocus) _keys.requestScopeFocus();
  }

  /// Whether a field in the book's own page has the keyboard, as in a quiz.
  bool _pageTyping = false;

  /// Asks the page after a touch, which is what gives a field the keyboard or
  /// takes it away. The page hears of it after Flutter does.
  Future<void> _askTyping() async {
    if (_engine is! EpubEngine) return;
    await Future<void>.delayed(const Duration(milliseconds: 300));
    if (!mounted || _closing || _touching > 0) return;
    final typing = await ReadingAids.typing().catchError((Object _) => false);
    if (!mounted || typing == _pageTyping) return;
    _pageTyping = typing;
    _listShortcuts();
  }

  /// What has the keyboard now (B5.1).
  KeyFocus get _keyFocus {
    final node = FocusManager.instance.primaryFocus;
    final at = node?.context;
    final page = _pageTyping ? KeyFocus.typing : KeyFocus.page;
    if (node == null || node == _keys || at == null) return page;
    if (at.widget is EditableText ||
        at.findAncestorWidgetOfExactType<EditableText>() != null) {
      return KeyFocus.typing;
    }
    if (_panelKeys.hasFocus) return KeyFocus.panel;
    // The book's own view takes the keyboard when it's touched.
    if (at.findAncestorWidgetOfExactType<ReadiumReaderWidget>() != null) {
      return page;
    }
    return KeyFocus.control;
  }

  /// Whether a sheet or a dialog is over the reader.
  bool get _covered {
    // Asked from the focus node's place in the tree: asked from the page's
    // own, every sheet that opens would rebuild the reader.
    final at = _keys.context;
    return at != null && ModalRoute.of(at)?.isCurrent == false;
  }

  /// Tells the system which keys work now: only Esc under a sheet, and none of
  /// the plain ones while typing. An iPad's page can keep the keyboard under a
  /// sheet, so Esc wouldn't reach the sheet by itself.
  void _listShortcuts() {
    if (!mounted || _closing) return;
    final engine = _engine;
    final focus = _keyFocus;
    final reading = engine != null && _failure == null && _keys.hasFocus;
    unawaited(
      _systemShortcuts.show([
        if (reading)
          for (final shortcut in readerShortcuts(
            rtl: engine.rtl,
            text: _textSteps,
            ruler: _ruled,
            rolls: _rolls,
          ))
            if (readerCommand(
                  shortcut.key,
                  rtl: engine.rtl,
                  focus: focus,
                  shift: shortcut.shift,
                  primary: shortcut.primary,
                  text: _textSteps,
                  ruler: _ruled,
                  rolls: _rolls,
                ) !=
                null)
              shortcut,
        if (engine != null && !reading && _covered)
          ...readerShortcuts(rtl: engine.rtl)
              .where((shortcut) => shortcut.command == ReaderCommand.close),
      ], _command),
    );
  }

  /// A key pressed while the reader is in front, and not taken by what has the
  /// focus.
  KeyEventResult _key(FocusNode _, KeyEvent event) {
    final engine = _engine;
    if (engine == null || _failure != null) return KeyEventResult.ignored;
    final focus = _keyFocus;
    final key = event.logicalKey;
    final volume = Platform.isAndroid && session.volumeTurns
        ? volumeTurn(key)
        : null;
    final keyboard = HardwareKeyboard.instance;
    final command = volume != null && focus != KeyFocus.typing
        ? (volume ? ReaderCommand.forward : ReaderCommand.back)
        : readerCommand(
            key,
            rtl: engine.rtl,
            focus: focus,
            shift: keyboard.isShiftPressed,
            // On an iPad Ctrl moves about in text, and Command is ours.
            primary:
                keyboard.isMetaPressed ||
                !Platform.isIOS && keyboard.isControlPressed,
            alt: keyboard.isAltPressed,
            text: _textSteps,
            ruler: _ruled,
            rolls: _rolls,
          );
    if (command == null) {
      // Moving to the controls with Tab: they have to be there.
      if (event is KeyDownEvent && key == LogicalKeyboardKey.tab) {
        _controls.value = true;
      }
      return KeyEventResult.ignored;
    }
    if (command == ReaderCommand.close && !_canClose) {
      return KeyEventResult.ignored;
    }
    if (event is KeyRepeatEvent) {
      // Held down: page after page, no faster than they can be drawn.
      final now = DateTime.now();
      if (!command.turns ||
          now.difference(_repeatedAt) < const Duration(milliseconds: 250)) {
        return KeyEventResult.handled;
      }
      _repeatedAt = now;
    }
    if (event is! KeyUpEvent) _command(command);
    return KeyEventResult.handled;
  }

  bool get _canClose =>
      _tapHint ||
      _notice != null ||
      _finishPrompt ||
      (_wide(_ctx) && _panel != null);

  void _command(ReaderCommand command) {
    final engine = _engine;
    if (engine == null || !mounted || _closing) return;
    _awake.activity();
    if (_covered) {
      if (command == ReaderCommand.close) {
        unawaited(Navigator.of(context).maybePop());
      }
      return;
    }
    if (_tapHint) setState(() => _tapHint = false);
    switch (command) {
      case ReaderCommand.forward || ReaderCommand.back:
        // As a turn on a tap does.
        _controls.value = false;
        unawaited(
          engine
              .turn(command == ReaderCommand.forward)
              .catchError((Object _) {}),
        );
      case ReaderCommand.rulerDown || ReaderCommand.rulerUp:
        unawaited(_moveRuler(command == ReaderCommand.rulerDown));
      case ReaderCommand.roll:
        _roller.currentState?.toggle();
      case ReaderCommand.chapterStart || ReaderCommand.chapterEnd:
        final end = command == ReaderCommand.chapterEnd;
        unawaited(_jumpFrom(() => engine.toChapterEdge(_position, end: end)));
      case ReaderCommand.goToPage:
        unawaited(_goToPage(engine));
      case ReaderCommand.search:
        unawaited(_search(engine));
        _focusPanel();
      case ReaderCommand.contents:
        _readingMarks(
          _book.contents.isEmpty
              ? ReadingMarksTab.bookmarks
              : ReadingMarksTab.contents,
        );
        _focusPanel();
      case ReaderCommand.bookmarks:
        _readingMarks(ReadingMarksTab.bookmarks);
        _focusPanel();
      case ReaderCommand.notes:
        _readingMarks(ReadingMarksTab.notes);
        _focusPanel();
      case ReaderCommand.bookmark:
        final current = _locator;
        if (current != null && hasReadingAnchor(current)) {
          // The bookmark's button shows what happened.
          _controls.value = true;
          unawaited(_toggleBookmark(current));
        }
      case ReaderCommand.aloud:
        if (_canSpeak(engine)) {
          _controls.value = true;
          unawaited(_readAloud(engine));
        }
      case ReaderCommand.settings:
        _settings();
        _focusPanel();
      case ReaderCommand.theme:
        _nextTheme();
      case ReaderCommand.larger:
        _stepText(1);
      case ReaderCommand.smaller:
        _stepText(-1);
      case ReaderCommand.usualSize:
        _stepText(0);
      case ReaderCommand.controls:
        _controls.value = !_controls.value;
      case ReaderCommand.close:
        if (_wide(_ctx) && _panel != null) {
          _closePanel();
        } else if (_notice != null) {
          _dismissNotice();
        } else if (_finishPrompt) {
          setState(() => _finishPrompt = false);
        }
      case ReaderCommand.shortcuts:
        unawaited(_showShortcuts(engine));
    }
  }

  /// Moves the keyboard into a panel a key has opened.
  void _focusPanel() {
    if (!_wide(_ctx) || _panel == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _panel != null) _panelKeys.requestFocus();
    });
  }

  /// Paper, Sepia, Dusk, Night and round again, from the one on the page.
  void _nextTheme() {
    if (session.reading.themeSchedule != null && session.ownReading == null) {
      ScaffoldMessenger.of(_ctx).showSnackBar(
        const SnackBar(
          content: Text('Your schedule sets the page colour by time of day.'),
        ),
      );
      return;
    }
    const themes = [
      PageTheme.paper,
      PageTheme.sepia,
      PageTheme.dusk,
      PageTheme.night,
    ];
    final now = themes.indexOf(session.readingNow.shownTheme(night: _appNight));
    unawaited(
      session.setReadingHere(
        session.readingHere.copyWith(
          pageTheme: themes[(now + 1) % themes.length],
        ),
      ),
    );
  }

  Future<void> _showShortcuts(ReaderEngine engine) => showDialog<void>(
    context: _ctx,
    builder: (context) => ShortcutList(
      shortcuts: readerShortcuts(
        rtl: engine.rtl,
        text: _textSteps,
        ruler: _ruled,
        rolls: _rolls,
      ),
      primary: Platform.isIOS ? '⌘' : 'Ctrl',
    ),
  );

  void _readingMarks([ReadingMarksTab? tab]) {
    final engine = _engine;
    if (engine == null) return;
    if (_wide(_ctx)) {
      // Another tab of the open panel, not the panel closed.
      if (_panel == _Panel.marks && tab != null && tab != _marksTab) {
        setState(() => _marksTab = tab);
        return;
      }
      _marksTab = tab;
      return _togglePanel(_Panel.marks);
    }
    showModalBottomSheet<void>(
      context: _ctx,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (context) => ReadingMarksSheet(
        session: session,
        book: _book,
        current: hasReadingAnchor(_locator) ? _locator : null,
        initialTab:
            tab ??
            (_book.contents.isEmpty
                ? ReadingMarksTab.bookmarks
                : ReadingMarksTab.contents),
        onOpen: (locator) {
          Navigator.pop(context);
          unawaited(_jumpFrom(() => engine.goTo(locator)));
        },
        onChapter: (chapter) {
          Navigator.pop(context);
          unawaited(_jumpFrom(() => engine.jump(chapter)));
        },
        printedPage: _printedAt(_locator),
        shown: _shownPage,
        onGoToPage: () {
          Navigator.pop(context);
          unawaited(_goToPage(engine));
        },
      ),
    );
  }

  /// Look up (backlog F6.2, B4.6): in the dictionaries kept on this device;
  /// without any, in the system's on iOS, and on Android in its apps for
  /// selected text, or Wiktionary.
  Future<void> _lookUp(String selected, Json locator) async {
    final term = lookupTerm(selected);
    if (term == null) {
      setState(() => _notice = 'Select a word or a short phrase to look up.');
      return;
    }
    final engine = _engine;
    final language = engine is EpubEngine ? engine.language : null;
    final text = locator['text'] as Json?;
    final sentence = sentenceAround(
      text?['before'] as String? ?? '',
      selected.trim(),
      text?['after'] as String? ?? '',
    );
    if (Dictionaries.instance.kept.isNotEmpty) {
      final next = await showWordPanel(
        _ctx,
        session: session,
        bookId: _book.id,
        term: term,
        elsewhere: Platform.isIOS ? 'System dictionary' : 'Other apps and web',
        translate: !Platform.isIOS,
        sentence: sentence,
        language: language ?? '',
      );
      if (!mounted || next == null) return;
      if (next == WordPanelAction.translate) return _translate(term);
    } else if (session.keepWords) {
      unawaited(
        session
            .keepWord(
              _book.id,
              term,
              sentence: sentence,
              language: language ?? '',
            )
            .catchError((Object _) {
              if (mounted) {
                setState(() => _notice = 'That word could not be kept.');
              }
            }),
      );
    }
    try {
      if (Platform.isIOS) {
        await lookUpOnIOS(term);
      } else {
        await lookUpOnAndroid(term, language);
      }
    } catch (_) {
      if (mounted) {
        setState(() => _notice = 'Nothing on this device can look that up.');
      }
    }
  }

  /// Translates a selection with the system's translator or, where there is
  /// none, a service the reader chose, asked for once (B4.6).
  Future<void> _translate(String selected) async {
    if (await translateOnAndroid(translateText(selected))) return;
    if (!mounted) return;
    var service = session.translateService;
    if (service == null) {
      service = await askTranslateService(_ctx, selected);
      if (service == null || !mounted) return;
      await session.setTranslateService(service);
    }
    try {
      await openInBrowser(
        service.page(
          selected,
          WidgetsBinding.instance.platformDispatcher.locale.languageCode,
        ),
      );
    } catch (_) {
      if (mounted) {
        setState(() => _notice = 'Could not open ${service!.label}.');
      }
    }
  }

  /// How this book is searched: Readium for EPUBs, on the device; the
  /// server's text index for PDFs (PR-4). Comics have no text.
  Future<List<TextSearchResult>> Function(String)? _searchFor(
    ReaderEngine? engine,
  ) => switch (engine) {
    final EpubEngine epub => epub.search,
    PdfEngine() => _pdfSearch,
    _ => null,
  };

  /// The PDF as flowing text (B6.7). The file's own text is read here; a scan's
  /// is the server's to know, and so is any on an Android that can't read it.
  Future<PdfWords?> _pdfWords(PdfEngine engine, int page) async {
    final own = await engine.pageText(page);
    if (own != null && own.trim().isNotEmpty) {
      return (text: own, recognised: false);
    }
    final known = own == null ? null : (text: own, recognised: false);
    final api = session.api;
    if (api == null) return known;
    try {
      final served = await api.pageText(_book.id, page);
      return (
        text: served['text'] as String? ?? '',
        recognised: served['source'] == 'recognised',
      );
    } catch (_) {
      // Offline, or an older server.
      return known;
    }
  }

  Future<void> _pageText(PdfEngine engine) => Navigator.of(_ctx).push(
    MaterialPageRoute<void>(
      builder: (context) => PdfTextPage(
        book: _book,
        page: engine.page,
        pageCount: engine.pageCount,
        read: (page) => _pdfWords(engine, page),
        turned: (page) =>
            unawaited(engine.seek(page).catchError((Object _) {})),
        colors: _readerColors,
        settings: session.readingNow,
        textScale: _textScale,
      ),
    ),
  );

  static const _pdfSearchNeedsServer = AppError(
    'Search in a PDF needs the server. Connect, then try again.',
  );

  Future<List<TextSearchResult>> _pdfSearch(String query) async {
    if (query.trim().length < 2) return const [];
    final api = session.api;
    if (api == null) {
      throw session is DeviceLibrary
          ? const AppError(
              'Search in a PDF needs a server. Add this book to your library '
              'to search it.',
            )
          : _pdfSearchNeedsServer;
    }
    final Json response;
    try {
      response = await api.searchBook(_book.id, query.trim());
    } on AppError catch (error) {
      if (error.unreachable) throw _pdfSearchNeedsServer;
      rethrow;
    }
    if (response['searchable'] == false) {
      throw const AppError('This PDF has no text to search. It may be a scan.');
    }
    return [
      for (final result in (response['results'] as List? ?? []).cast<Json>())
        if (Locator.fromJson(result['locator'] as Json?) case final locator?)
          TextSearchResult(
            locator: locator,
            chapterTitle: result['chapter'] as String?,
          ),
    ];
  }

  /// A tap on an image also reaches Readium, which turns the page when the
  /// image is in the turning part of the page. Whichever comes first, the
  /// image tap or the turn, the reader goes back to the image's page.
  DateTime _imageTapAt = DateTime(0);
  Json? _imagePage;
  DateTime _movedAt = DateTime(0);
  Json? _beforeMove;
  static const _imageTurnWindow = Duration(milliseconds: 600);

  void _imageTapped(String href, String? caption) {
    if (_engine case final EpubEngine engine) {
      final now = DateTime.now();
      _imageTapAt = now;
      _imagePage = _locator;
      if (now.difference(_movedAt) < _imageTurnWindow && _beforeMove != null) {
        _imagePage = _beforeMove;
        unawaited(_returnTo(_beforeMove!));
      }
      unawaited(showBookImage(_ctx, engine.image(href), caption: caption));
    }
  }

  void _drawingTapped(Drawing drawing) {
    if (!mounted || _closing || _covered) return;
    unawaited(
      showBookImage(
        _ctx,
        MemoryImage(drawing.png ?? Uint8List(0)),
        caption: drawing.caption,
      ),
    );
  }

  /// The new text size, in a small label for a moment (B3.7).
  String? _sizeSaid;
  Timer? _sizeTimer;

  /// Whether the reading ruler is on the page (B3.11).
  bool get _ruled =>
      session.rulerLines > 0 && _engine is EpubEngine && !_book.fixed;

  /// Whether the page offers to scroll by itself. Reading aloud moves the page
  /// too, and has its own bar there.
  bool get _rolls =>
      session.autoScroll &&
      (_engine?.rolls ?? false) &&
      !(_aloud?.on ?? false) &&
      _aloud?.error == null;
  final _roller = GlobalKey<AutoScrollBarState>();

  /// Moves the ruler, or turns the page past its last line or before its first.
  Future<void> _moveRuler(bool forward) async {
    final engine = _engine;
    if (engine is! EpubEngine) return;
    try {
      if (!await engine.moveRuler(forward)) await engine.turn(forward);
    } catch (_) {
      // The page has gone.
    }
  }

  /// Whether the open book's text can change size.
  bool get _textSteps => _engine is EpubEngine && !_book.fixed;

  /// One text size up or down, or with 0 back to the usual one.
  void _stepText(int step) {
    if (!_textSteps || !mounted || _closing) return;
    final size = (session.readingHere.textSize(_textScale) + step).clamp(
      0,
      ReadingSettings.textSizes - 1,
    );
    unawaited(
      session.setReadingHere(
        step == 0
            ? session.readingHere.withUsualTextSize()
            : session.readingHere.copyWith(textSize: size),
      ),
    );
    setState(
      () => _sizeSaid = step == 0
          ? 'Usual text size'
          : 'Text size ${size + 1} of ${ReadingSettings.textSizes}',
    );
    _sizeTimer?.cancel();
    _sizeTimer = Timer(const Duration(milliseconds: 1600), () {
      if (mounted) setState(() => _sizeSaid = null);
    });
  }

  void _undoImageTurn(Json? before, Json now) {
    final at = DateTime.now();
    _movedAt = at;
    _beforeMove = before;
    final page = _imagePage;
    if (page != null &&
        at.difference(_imageTapAt) < _imageTurnWindow &&
        !sameReadingPage(page, now)) {
      _imagePage = null;
      unawaited(_returnTo(page));
    }
  }

  Future<void> _returnTo(Json locator) async {
    _jumpedAt = DateTime.now(); // not a place to go Back from
    try {
      await _engine?.goTo(locator);
    } catch (_) {}
  }

  /// "Page 14", by the printed number when the PDF has one.
  String _pageName(int page) => 'Page ${_pageNumber(page)}';

  String _pageNumber(int page) {
    final labels = _book.pageLabels;
    return page >= 1 && page <= labels.length ? labels[page - 1] : '$page';
  }

  Future<void> _search(ReaderEngine engine, [String query = '']) async {
    final search = _searchFor(engine);
    if (search == null) return;
    if (_wide(_ctx)) {
      // A search for selected text opens on it; the button toggles.
      if (query.isNotEmpty) {
        setState(() {
          _searchQuery = query;
          _searchStarts++;
          _panel = _Panel.search;
        });
      } else {
        _togglePanel(_Panel.search);
      }
      return;
    }
    final target = await showModalBottomSheet<Locator>(
      context: _ctx,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) =>
          BookSearchSheet(search: search, initial: query, pageName: _pageName),
    );
    if (target == null || !mounted) return;
    await _showMatch(engine, target);
  }

  Future<void> _showMatch(ReaderEngine engine, Locator target) async {
    // Stepping through one search beside the page: Back returns to where the
    // search started, not to the match before.
    final search = '$_searchStarts/$_searchQuery';
    if (_panel != _Panel.search || _searchJumped != search) _left(_locator);
    _searchJumped = _panel == _Panel.search ? search : null;
    // The match is on the page: so are the keys.
    if (_panelKeys.hasFocus) _keys.requestScopeFocus();
    try {
      if (engine is EpubEngine) {
        await engine.showSearchResult(target, _readerColors);
      } else {
        await engine.goTo(target.toJson());
      }
    } catch (error) {
      if (mounted) {
        setState(
          () => _notice = errorMessage(error, 'Could not open this match.'),
        );
      }
    }
  }

  /// Whether "Aa" opens a sidebar beside the page (backlog R1.1).
  bool _wide(BuildContext context) => MediaQuery.sizeOf(context).width >= 1000;

  /// The page with the settings sidebar beside it when open on a wide screen:
  /// the page narrows and reflows instead of being covered. Back closes it.
  Widget _withSidebar(BuildContext context, Widget page) {
    final engine = _engine;
    final panel = _wide(context) && engine != null ? _panel : null;
    return PopScope(
      canPop: panel == null,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _closePanel();
      },
      child: Row(
        // Full height: the sidebar's surface runs under the status bar too.
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(child: page),
          if (panel != null)
            SizedBox(
              width: readerPanelWidth,
              child: FocusScope(
                node: _panelKeys,
                child: switch (panel) {
                  _Panel.settings => ReadingSettingsSheet(
                    session: session,
                    appNight: _appNight,
                    comic: engine is ComicEngine ? engine : null,
                    pdf: engine is PdfEngine ? engine : null,
                    epub: engine is EpubEngine ? engine : null,
                    onClose: _closePanel,
                  ),
                  // Choosing a chapter or a mark moves the page and leaves the
                  // panel open.
                  _Panel.marks => ReadingMarksSheet(
                    key: ValueKey((_book.id, _marksTab)),
                    session: session,
                    book: _book,
                    current: hasReadingAnchor(_locator) ? _locator : null,
                    initialTab:
                        _marksTab ??
                        (_book.contents.isEmpty
                            ? ReadingMarksTab.bookmarks
                            : ReadingMarksTab.contents),
                    onOpen: (locator) =>
                        unawaited(_jumpFrom(() => engine!.goTo(locator))),
                    onChapter: (chapter) =>
                        unawaited(_jumpFrom(() => engine!.jump(chapter))),
                    printedPage: _printedAt(_locator),
                    shown: _shownPage,
                    onGoToPage: () => unawaited(_goToPage(engine!)),
                    onClose: _closePanel,
                  ),
                  _Panel.search => switch (_searchFor(engine)) {
                    final search? => BookSearchSheet(
                      // Typing doesn't restart it; a new selected-text
                      // search does.
                      key: ValueKey(_searchStarts),
                      search: search,
                      pageName: _pageName,
                      initial: _searchQuery,
                      onQuery: (query) => _searchQuery = query,
                      onOpen: (match) => unawaited(_showMatch(engine!, match)),
                      onClose: _closePanel,
                    ),
                    null => const SizedBox.shrink(),
                  },
                },
              ),
            ),
        ],
      ),
    );
  }

  void _settings() {
    final engine = _engine;
    if (_wide(_ctx)) return _togglePanel(_Panel.settings);
    showModalBottomSheet<void>(
      context: _ctx,
      isScrollControlled: true,
      // A clear barrier so changes preview live on the page; the sheet draws
      // its own surface so it recolours with the page theme.
      barrierColor: Colors.transparent,
      backgroundColor: Colors.transparent,
      elevation: 0,
      builder: (context) => ReadingSettingsSheet(
        session: session,
        appNight: _appNight,
        comic: engine is ComicEngine ? engine : null,
        pdf: engine is PdfEngine ? engine : null,
        epub: engine is EpubEngine ? engine : null,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Theme(
      data: session.readingNow.theme(
        night: _appNight,
        highContrast: _highContrast,
        accent: session.accent,
      ),
      child: FocusScope(
        node: _keys,
        autofocus: true,
        onKeyEvent: _key,
        child: Builder(builder: _page),
      ),
    );
  }

  Widget _page(BuildContext context) {
    _themedContext = context;
    final engine = _engine;
    final failure = _failure;
    final offer = _remoteOffer;
    final c = context.colors;
    final inset = MediaQuery.viewPaddingOf(context);
    final gutter = pageGutter(context);
    final current = _locator;
    final shownPage = _shownPage;
    final here = {
      for (final mark in _marks)
        if (markShown(shownPage, mark.locator)) mark.kind,
    };
    final bookmarked = here.contains(ReadingMarkKind.bookmark);
    // The rotation lock is for tablets with the whole screen (TAB-6).
    final canLock =
        _canHold &&
        MediaQuery.sizeOf(context).shortestSide >= 600 &&
        fillsScreen(context);
    _applyRotation(canLock, MediaQuery.orientationOf(context));
    // The panel beside the page, marked on its button in the top bar.
    final shown = _wide(context) ? _panel : null;
    final brightness = _brightnessValue;
    _deviceLooks = _looksNow;
    if (!_closing) _brightness.apply(brightness);
    final dim = brightness == null ? 0.0 : dimming(brightness);
    final page = _withSidebar(
      context,
      Scaffold(
        // The keyboard (search beside the page, TAB-9) goes over the book
        // rather than squeezing it; what has a text field makes room itself.
        resizeToAvoidBottomInset: false,
        body: Stack(
          fit: StackFit.expand,
          children: [
            if (engine != null && failure == null)
              Padding(
                padding: _book.paged
                    ? EdgeInsets.zero
                    : EdgeInsets.only(
                        top: inset.top + 48,
                        bottom: inset.bottom + 72,
                      ),
                // Every touch counts as reading: zooming a comic page or
                // scrolling keeps the screen on, as a page turn does.
                child: Listener(
                  behavior: HitTestBehavior.translucent,
                  onPointerDown: (_) {
                    _touching++;
                    _awake.activity();
                  },
                  onPointerUp: (_) {
                    _touching = max(0, _touching - 1);
                    unawaited(_askTyping());
                  },
                  onPointerCancel: (_) => _touching = max(0, _touching - 1),
                  child: PageMouse(
                    rtl: engine.rtl,
                    turns: () => engine.wheelTurns,
                    turn: (forward) => _command(
                      forward ? ReaderCommand.forward : ReaderCommand.back,
                    ),
                    child: PageFade(
                      on: !session.eInk,
                      color: () => engine is ComicEngine
                          ? engine.backgroundColor(engine.current) ?? c.bg
                          : c.bg,
                      child: _pageArea(engine),
                    ),
                  ),
                ),
              )
            else
              Center(
                child: Padding(
                  padding: EdgeInsets.all(gutter),
                  child: failure != null
                      ? InlineError(
                          message: errorMessage(
                            failure,
                            'Could not open this book. The file may be damaged or use an unsupported format.',
                          ),
                          onRetry: _open,
                          onReport: _report,
                        )
                      : ListenableBuilder(
                          listenable: session.downloads,
                          builder: (context, _) {
                            final progress = session.downloads.progress(
                              _account,
                              _book,
                            );
                            return ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 320),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    progress == null
                                        ? 'Opening book…'
                                        : progress < 0
                                        ? 'Downloading…'
                                        : 'Downloading · ${(progress * 100).round()}%',
                                  ),
                                  const SizedBox(height: 12),
                                  LinearProgressIndicator(
                                    value: progress == null || progress < 0
                                        ? null
                                        : progress,
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                ),
              ),
            Positioned(
              top: inset.top,
              left: 0,
              right: 0,
              child: SlowWorkLine(work: _applying),
            ),
            // Warmth: an amber wash over the page (pointer events pass through).
            if (here.isNotEmpty && engine != null && failure == null)
              Positioned(
                top: inset.top,
                right: gutter - 4,
                child: MarkCorner(
                  here: here,
                  onTap: () => _readingMarks(
                    here.contains(ReadingMarkKind.bookmark)
                        ? ReadingMarksTab.bookmarks
                        : ReadingMarksTab.notes,
                  ),
                ),
              ),
            if (_sizeSaid case final said?)
              Positioned(
                top: inset.top + 60,
                left: 0,
                right: 0,
                child: IgnorePointer(child: Center(child: SizeLabel(said))),
              ),
            if (_rolls && failure == null)
              Positioned(
                left: 0,
                right: 0,
                bottom: inset.bottom + 84,
                child: Center(
                  child: AutoScrollBar(
                    key: _roller,
                    speed: session.scrollSpeed,
                    setSpeed: (speed) =>
                        unawaited(session.setScrollSpeed(speed)),
                    roll: (pace) {
                      if (pace > 0) _awake.activity();
                      return engine!.roll(pace);
                    },
                    onward: () => engine is EpubEngine
                        ? engine.turn(true)
                        : Future.value(),
                    held: () => _touching > 0 || _covered,
                    colors: c,
                  ),
                ),
              ),
            if (session.eInk)
              Positioned.fill(
                child: EInkRefresh(turns: _turns, every: session.eInkRefresh),
              ),
            if (session.readingNow.warmthTint case final Color tint)
              Positioned.fill(
                child: IgnorePointer(child: ColoredBox(color: tint)),
              ),
            if (_tapHint && engine != null && failure == null)
              Positioned.fill(
                child: TapZonesHint(
                  rtl: engine.rtl,
                  zones: session.tapZones,
                  closed: () => setState(() => _tapHint = false),
                ),
              ),
            Positioned(
              left: 0,
              top: 0,
              right: 0,
              child: _chrome(
                ColoredBox(
                  color: _book.paged ? c.bg.withValues(alpha: 0.94) : c.bg,
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(
                      gutter - 8,
                      inset.top,
                      gutter - 8,
                      0,
                    ),
                    child: Row(
                      children: [
                        IconButton(
                          tooltip: 'Back',
                          icon: const Icon(Icons.chevron_left),
                          onPressed: () {
                            _flush();
                            Navigator.pop(context);
                          },
                        ),
                        Expanded(
                          child: Text(
                            _book.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.center,
                            style: PaperText.readerTitle.copyWith(
                              color: c.textTertiary,
                            ),
                          ),
                        ),
                        if (engine != null && _searchFor(engine) != null)
                          _marked(
                            shown == _Panel.search,
                            IconButton(
                              icon: const Icon(Icons.search),
                              color: shown == _Panel.search ? c.accent : null,
                              tooltip: 'Search in book',
                              onPressed: () => _search(engine),
                            ),
                          ),
                        if (engine != null && canLock)
                          IconButton(
                            icon: const Icon(Icons.screen_rotation),
                            selectedIcon: const Icon(
                              Icons.screen_lock_rotation,
                            ),
                            isSelected: _held != null,
                            tooltip: _held == null
                                ? 'Lock rotation'
                                : 'Unlock rotation',
                            onPressed: _toggleRotation,
                          ),
                        if (widget.keep != null && engine != null)
                          _keeping
                              ? const Padding(
                                  padding: EdgeInsets.all(14),
                                  child: SizedBox.square(
                                    dimension: 20,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      semanticsLabel: 'Downloading',
                                    ),
                                  ),
                                )
                              : IconButton(
                                  icon: const Icon(Icons.download_outlined),
                                  tooltip: 'Download to keep',
                                  onPressed: _keepStreamed,
                                ),
                        if (engine != null && widget.streamed == null)
                          IconButton(
                            icon: const Icon(Icons.bookmark_add_outlined),
                            selectedIcon: const Icon(Icons.bookmark),
                            isSelected: bookmarked,
                            tooltip: bookmarked
                                ? 'Remove bookmark'
                                : 'Bookmark this page',
                            onPressed:
                                current == null ||
                                    !hasReadingAnchor(current) ||
                                    _bookmarkBusy
                                ? null
                                : () => _toggleBookmark(current),
                          ),
                        if (engine != null && _canSpeak(engine))
                          IconButton(
                            icon: const Icon(Icons.volume_up_outlined),
                            selectedIcon: const Icon(Icons.volume_up),
                            isSelected: _aloud?.on ?? false,
                            tooltip: 'Read aloud',
                            onPressed: () => unawaited(_readAloud(engine)),
                          ),
                        if (engine is PdfEngine)
                          IconButton(
                            icon: const Icon(Icons.article_outlined),
                            tooltip: 'Page text',
                            onPressed: () => _pageText(engine),
                          ),
                        if (engine is ComicEngine || engine is PdfEngine)
                          IconButton(
                            icon: const Icon(Icons.grid_view),
                            tooltip: 'Pages',
                            onPressed: () => _pageGrid(engine!),
                          ),
                        if (engine != null && widget.streamed == null)
                          _marked(
                            shown == _Panel.marks,
                            IconButton(
                              icon: const Icon(Icons.list),
                              color: shown == _Panel.marks ? c.accent : null,
                              tooltip: 'Contents and reading marks',
                              onPressed: _readingMarks,
                            ),
                          ),
                        if (engine != null)
                          _marked(
                            shown == _Panel.settings,
                            TextButton(
                              onPressed: _settings,
                              child:
                                  engine is ComicEngine || engine is PdfEngine
                                  ? const Icon(
                                      Icons.tune,
                                      semanticLabel: 'Reading settings',
                                    )
                                  : Text(
                                      'Aa',
                                      style: PaperText.readerAa.copyWith(
                                        color: shown == _Panel.settings
                                            ? c.accent
                                            : c.textTertiary,
                                      ),
                                      semanticsLabel: 'Reading settings',
                                    ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            if (engine != null && failure == null)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: _chrome(
                  Stack(
                    children: [
                      // The slider's touch area reaches 16 px over the text.
                      // Nothing is drawn there, so the last line shows.
                      Positioned.fill(
                        top: _book.paged ? 0 : 16,
                        child: ColoredBox(
                          color: _book.paged
                              ? c.bg.withValues(alpha: 0.94)
                              : c.bg,
                        ),
                      ),
                      Padding(
                        padding: EdgeInsets.fromLTRB(
                          gutter,
                          0,
                          gutter,
                          inset.bottom + 12,
                        ),
                        child: _footer(engine),
                      ),
                    ],
                  ),
                ),
              ),
            // The time while the chrome is hidden (TAB-8); the footer shows
            // it while the chrome is up.
            if (session.readerClock && engine != null && failure == null)
              Positioned(
                right: gutter,
                bottom: inset.bottom + (_book.paged ? 8 : 24),
                child: _withoutChrome(
                  DecoratedBox(
                    decoration: BoxDecoration(
                      color: _book.paged
                          ? c.bg.withValues(alpha: 0.8)
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      child: ReaderClock(
                        style: PaperText.status.copyWith(color: c.textTertiary),
                      ),
                    ),
                  ),
                ),
              ),
            if (failure == null &&
                engine != null &&
                offer == null &&
                !_finishPrompt &&
                _notice == null &&
                _jumps.target != null)
              Positioned(
                left: gutter,
                right: gutter,
                bottom: inset.bottom + 86,
                child: Center(child: _backPill(_jumps.target!)),
              ),
            if (failure == null && offer != null && engine != null)
              Positioned(
                left: gutter,
                right: gutter,
                bottom: inset.bottom + 86,
                child: _readerPrompt(
                  _resumeMessage(offer),
                  primary: 'Jump',
                  secondary: 'Stay',
                  onPrimary: _offerBusy ? null : () => _resolveOffer(true),
                  onSecondary: _offerBusy ? null : () => _resolveOffer(false),
                ),
              )
            else if (_finishPrompt)
              Positioned(
                left: gutter,
                right: gutter,
                bottom: inset.bottom + 86,
                child: switch (_next) {
                  final next? => _readerPrompt(
                    'You reached the last page.',
                    primary: 'Read next: ${next.title}',
                    secondary: 'Later',
                    third: 'Mark as finished',
                    onPrimary: () => _readNext(next),
                    onSecondary: () => setState(() => _finishPrompt = false),
                    onThird: _markFinished,
                  ),
                  null => _readerPrompt(
                    'You reached the last page.',
                    primary: 'Mark as finished',
                    secondary: 'Later',
                    onPrimary: _markFinished,
                    onSecondary: () => setState(() => _finishPrompt = false),
                  ),
                },
              )
            else if (_notice != null)
              Positioned(
                left: gutter,
                right: gutter,
                bottom: inset.bottom + 86,
                child: InlineError(
                  message: _notice!,
                  onRetry: _retryNotice == null
                      ? null
                      : () {
                          final retry = _retryNotice;
                          _dismissNotice();
                          retry?.call();
                        },
                  onDismiss: _dismissNotice,
                ),
              ),
          ],
        ),
      ),
    );
    // Below the screen's lowest brightness: a dark layer over everything,
    // added last so the reader under it is kept.
    return Stack(
      fit: StackFit.expand,
      children: [
        page,
        if (dim > 0)
          Positioned.fill(
            child: IgnorePointer(
              child: ColoredBox(color: Colors.black.withValues(alpha: dim)),
            ),
          ),
      ],
    );
  }

  Widget _readerPrompt(
    String message, {
    required String primary,
    required String secondary,
    required VoidCallback? onPrimary,
    required VoidCallback? onSecondary,
    String? third,
    VoidCallback? onThird,
  }) => Material(
    color: _ctx.colors.surface,
    borderRadius: BorderRadius.circular(12),
    child: Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(message),
          Wrap(
            children: [
              TextButton(onPressed: onPrimary, child: Text(primary)),
              if (third != null)
                TextButton(onPressed: onThird, child: Text(third)),
              TextButton(onPressed: onSecondary, child: Text(secondary)),
            ],
          ),
        ],
      ),
    ),
  );

  void _dismissNotice() => setState(() {
    _notice = null;
    _retryNotice = null;
  });

  /// Shown while the chrome is hidden, out of the way of touches.
  /// "Back to page 45": shown for a while after a jump, and with the chrome.
  Widget _backPill(Json target) {
    final c = _ctx.colors;
    final page = locatorPosition(target);
    final label = page == null
        ? 'Back'
        : 'Back to page ${_printedAt(target) ?? _pageNumber(page)}';
    return ValueListenableBuilder(
      valueListenable: _controls,
      builder: (context, controls, _) {
        final shown = controls || _backFresh || _spoken;
        return ExcludeSemantics(
          excluding: !shown,
          child: IgnorePointer(
            ignoring: !shown,
            child: AnimatedOpacity(
              opacity: shown ? 1 : 0,
              duration: MediaQuery.disableAnimationsOf(context)
                  ? Duration.zero
                  : PaperMotion.chromeFade,
              child: Material(
                color: c.surface,
                elevation: 2,
                shape: StadiumBorder(side: BorderSide(color: c.line)),
                child: InkWell(
                  customBorder: const StadiumBorder(),
                  onTap: () => unawaited(_goBack()),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(14, 10, 18, 10),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.undo, size: 18, color: c.accent),
                        const SizedBox(width: 8),
                        Text(
                          label,
                          style: PaperText.body.copyWith(color: c.ink),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _withoutChrome(Widget child) => IgnorePointer(
    child: ValueListenableBuilder(
      valueListenable: _controls,
      child: child,
      builder: (context, up, child) => ExcludeSemantics(
        excluding: up || _spoken,
        child: AnimatedOpacity(
          opacity: up || _spoken ? 0 : 1,
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : PaperMotion.chromeFade,
          child: child,
        ),
      ),
    ),
  );

  Widget _chrome(Widget child) => ValueListenableBuilder(
    valueListenable: _controls,
    child: child,
    builder: (context, up, child) {
      final visible = up || _spoken;
      return IgnorePointer(
        ignoring: !visible,
        child: ExcludeSemantics(
          excluding: !visible,
          child: AnimatedOpacity(
            opacity: visible ? 1 : 0,
            // Reduce Motion: show and hide the chrome instantly.
            duration: MediaQuery.disableAnimationsOf(context)
                ? Duration.zero
                : PaperMotion.chromeFade,
            child: child,
          ),
        ),
      );
    },
  );

  /// The printed page or pages of an EPUB at [locator] (B4.3).
  String? _printedAt(Json? locator) {
    final engine = _engine;
    if (engine is! EpubEngine || engine.printPages.isEmpty) return null;
    final page = (locator?['locations'] as Json?)?['physicalPage'];
    return page is String && page.isNotEmpty ? page : null;
  }

  PrintedPages _printedPages(ReaderEngine engine) => switch (engine) {
    PdfEngine() when _book.pageLabels.length == engine.pageCount =>
      PrintedPages(labels: _book.pageLabels, pages: engine.pageCount),
    final EpubEngine epub when epub.printPages.isNotEmpty => PrintedPages(
      labels: epub.printPages,
      pages: engine.pageCount,
    ),
    _ => PrintedPages.plain(engine.pageCount),
  };

  /// Small pictures of a PDF's pages, drawn by the server (B8.3); null when
  /// there's no server to ask.
  final _pdfThumbs = <int, Future<ImageProvider>>{};
  static const _pdfThumbsKept = 200;
  Future<ImageProvider>? _pdfThumbnail(int index) {
    final api = session.api;
    if (api == null) return null;
    // The latest looked at are kept.
    if (_pdfThumbs.remove(index) case final kept?) {
      return _pdfThumbs[index] = kept;
    }
    if (_pdfThumbs.length >= _pdfThumbsKept) {
      _pdfThumbs.remove(_pdfThumbs.keys.first);
    }
    return _pdfThumbs.putIfAbsent(index, () async {
      try {
        return MemoryImage(
          await api.bytes('${api.bookPath(_book.id)}/pages/$index?w=160'),
        );
      } catch (_) {
        _pdfThumbs.remove(index);
        rethrow;
      }
    });
  }

  /// Every page at a glance (B8.3).
  Future<void> _pageGrid(ReaderEngine engine) async {
    final count = engine.pageCount;
    if (count <= 0) return;
    final printed = _printedPages(engine);
    final chosen = await showPageGrid(
      _ctx,
      count: count,
      current: (_position - 1).clamp(0, count - 1),
      bookmarked: {
        for (final mark in _marks)
          if (mark.kind == ReadingMarkKind.bookmark)
            if (locatorPosition(mark.locator) case final page?) page - 1,
      },
      label: (index) => printed.labelOf(index + 1) ?? '${index + 1}',
      thumbnail: (index) => PageThumbnail(
        number: index + 1,
        image: engine is ComicEngine
            ? SynchronousFuture(engine.thumbnail(index))
            : _pdfThumbnail(index),
      ),
    );
    if (chosen == null || !mounted) return;
    await _jumpFrom(() => engine.seek(chosen + 1));
  }

  Future<void> _goToPage(ReaderEngine engine) async {
    final target = await showGoToPage(_ctx, _printedPages(engine));
    if (target == null || !mounted) return;
    await _jumpFrom(() async {
      if (target.page case final page?) {
        await engine.seek(page);
      } else if (engine is EpubEngine) {
        await engine.goToPrintPage(target.index!);
      } else {
        await engine.seek(target.index! + 1);
      }
    });
  }

  Widget _footer(ReaderEngine engine) {
    final c = _ctx.colors;
    final total = engine.pageCount;
    if (total <= 0) return const SizedBox.shrink();
    final page = (_dragging ?? _position).clamp(1, total);
    final chapter = _book.chapterAt(page);
    final place = ReadingPlace(_book, session.wordsPerMinute, pageCount: total);
    final locations = _locator?['locations'] as Json?;
    final progress = _dragging == null
        ? (locations?['totalProgression'] as num?)?.toDouble()
        : null;
    final choice = session.readerFooter;
    final said = place.text(page, progress ?? page / total, choice);
    // Nothing chosen: the page number goes too, but a tap still brings the
    // next choice.
    final quiet =
        _dragging == null && place.shown(page, choice) == FooterChoice.none;
    final printed = _dragging == null
        ? _printedAt(_locator) ?? _printedPages(engine).labelOf(page)
        : _printedPages(engine).labelOf(page);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (_aloud case final ReadAloud aloud
            when aloud.on || aloud.error != null)
          ReadAloudBar(aloud),
        if (_dragging != null && engine is ComicEngine)
          Align(
            alignment: Alignment.center,
            child: SizedBox(
              width: 68,
              height: 90,
              child: ComicImage(
                engine: engine,
                index: page - 1,
                thumbnail: true,
              ),
            ),
          ),
        SliderTheme(
          data: SliderTheme.of(_ctx).copyWith(
            trackHeight: 3,
            thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 5.5),
            activeTrackColor: c.progressSoft,
            inactiveTrackColor: c.line,
            thumbColor: c.accent,
            showValueIndicator: ShowValueIndicator.onDrag,
          ),
          child: Row(
            children: [
              if (_spoken) _turnButton(engine, forward: engine.rtl),
              Expanded(
                child: Slider(
                  min: 1,
                  max: total.toDouble(),
                  value: page.toDouble(),
                  label: _dragging != null && chapter != null
                      ? 'Page $page · ${chapter.title}'
                      : 'Page $page',
                  semanticFormatterCallback: (value) =>
                      'Page ${value.round()} of $total',
                  onChanged: total <= 1
                      ? null
                      : (value) => setState(() => _dragging = value.round()),
                  onChangeEnd: (value) {
                    setState(() => _dragging = null);
                    unawaited(_jumpFrom(() => engine.seek(value.round())));
                  },
                ),
              ),
              if (_spoken) _turnButton(engine, forward: !engine.rtl),
            ],
          ),
        ),
        Row(
          children: [
            Expanded(
              child: quiet
                  ? const SizedBox.shrink()
                  : Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: _footerButton(
                        hint: 'Go to page',
                        text: printed != null
                            ? 'Page $printed · $page of $total'
                            : 'Page $page of $total',
                        onTap: () => unawaited(_goToPage(engine)),
                      ),
                    ),
            ),
            if (session.readerClock)
              ReaderClock(
                style: PaperText.status.copyWith(color: c.textTertiary),
              ),
            Expanded(
              child: Align(
                alignment: AlignmentDirectional.centerEnd,
                child: _footerButton(
                  hint: 'Change what this says',
                  text: said,
                  onTap: () => unawaited(
                    session.setReaderFooter(place.next(page, choice)),
                  ),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  /// A button to turn the page, for a screen reader: swipes and taps on the
  /// page are its own then.
  Widget _turnButton(ReaderEngine engine, {required bool forward}) =>
      IconButton(
        tooltip: forward ? 'Next page' : 'Previous page',
        icon: Icon(
          forward == engine.rtl ? Icons.chevron_left : Icons.chevron_right,
        ),
        onPressed: () =>
            _command(forward ? ReaderCommand.forward : ReaderCommand.back),
      );

  Widget _footerButton({
    required String hint,
    required String text,
    required VoidCallback onTap,
  }) => Semantics(
    button: true,
    hint: hint,
    label: text.isEmpty ? 'Place in the book' : null,
    child: InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(6),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 72),
          child: Text(
            text,
            textAlign: hint == 'Go to page' ? TextAlign.start : TextAlign.end,
            style: PaperText.status.copyWith(color: _ctx.colors.textTertiary),
          ),
        ),
      ),
    ),
  );
}

/// Every shortcut, for the ? key (B5.1).
/// The text size just chosen, over the page (B3.7).
class SizeLabel extends StatelessWidget {
  const SizeLabel(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Semantics(
      liveRegion: true,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: c.ink,
          borderRadius: BorderRadius.circular(999),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Text(text, style: PaperText.label.copyWith(color: c.bg)),
        ),
      ),
    );
  }
}

class ShortcutList extends StatelessWidget {
  const ShortcutList({
    super.key,
    required this.shortcuts,
    required this.primary,
  });

  final List<ReaderShortcut> shortcuts;

  /// What Ctrl is called here.
  final String primary;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return AlertDialog(
      title: const Text('Keyboard shortcuts'),
      constraints: const BoxConstraints(maxWidth: 440),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final shortcut in shortcuts.where((s) => s.listed))
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 5),
                child: Row(
                  children: [
                    SizedBox(
                      width: 132,
                      child: Text(
                        [
                          if (shortcut.primary) primary,
                          if (shortcut.shift) 'Shift',
                          shortcut.name,
                        ].join(' + '),
                        style: PaperText.body.copyWith(
                          color: c.ink,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    Expanded(
                      child: Text(
                        shortcut.command.label,
                        style: PaperText.body.copyWith(color: c.ink),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Close'),
        ),
      ],
    );
  }
}

/// The panels that open beside the page on a wide screen.
enum _Panel { settings, marks, search }

/// A footnote or endnote over the page (PR-7). Pops true for "Go to note".
class _NoteSheet extends StatelessWidget {
  const _NoteSheet({required this.note});
  final Footnote note;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.5,
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Semantics(
                header: true,
                child: Text(
                  'Note',
                  style: PaperText.sheetTitle.copyWith(color: c.ink),
                ),
              ),
              const SizedBox(height: 12),
              Flexible(
                child: SingleChildScrollView(
                  child: SelectableText(
                    note.text,
                    style: Theme.of(context).textTheme.bodyLarge
                        ?.copyWith(color: c.ink, height: 1.5),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: () => Navigator.pop(context, true),
                    child: const Text('Go to note'),
                  ),
                  TextButton(
                    onPressed: () => Navigator.pop(context, false),
                    child: const Text('Close'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
