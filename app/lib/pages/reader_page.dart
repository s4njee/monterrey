import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_readium/flutter_readium.dart' show Locator;
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

import '../data/api.dart';
import '../data/models.dart';
import '../data/reading_settings.dart';
import '../data/reading_sync.dart';
import '../data/sync_journal.dart';
import '../data/session.dart';
import '../reader/comic_engine.dart';
import '../reader/epub_engine.dart';
import '../reader/pdf_engine.dart';
import '../reader/reader_engine.dart';
import '../reader/spreads.dart';
import '../theme/paper_theme.dart';
import 'common.dart';
import 'book_search_sheet.dart';
import 'highlight_editor.dart';
import 'reading_settings_sheet.dart';

class ReaderPage extends StatefulWidget {
  const ReaderPage({
    super.key,
    required this.session,
    required this.book,
    this.chapter,
    this.startAt,
    this.restart = false,
    this.streamComic = false,
  });

  final Session session;
  final Book book;
  final Chapter? chapter;

  /// Opens at this Locator (e.g. a note's passage) instead of the saved position.
  final Json? startAt;
  final bool restart;
  final bool streamComic;

  @override
  State<ReaderPage> createState() => _ReaderPageState();
}

class _ReaderPageState extends State<ReaderPage> with WidgetsBindingObserver {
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
  int? _dragging;
  Object? _failure;
  String? _notice;
  VoidCallback? _retryNotice;
  bool _started = false;
  bool _closing = false;
  Future<void> _saving = Future.value();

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
  PaperColors get _readerColors =>
      session.reading.palette(night: _appNight, highContrast: _highContrast);
  ReadingSettings? _appliedReading;
  bool _sidebarOpen = false;

  // Reading-speed sampling: the page and time of the last forward page turn.
  int? _samplePosition;
  DateTime? _sampleAt;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _controls.addListener(_updateSystemBars);
    session.syncUpdates.addListener(_refreshHighlights);
    session.addListener(_sessionChanged);
  }

  // Settings can change from the sheet or arrive from another device.
  void _sessionChanged() {
    if (!mounted || _closing || session.reading == _appliedReading) return;
    setState(() {});
    _applyPreferences();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_started) {
      _started = true;
      unawaited(_open());
    } else {
      _applyPreferences();
    }
  }

  Future<void> _open() async {
    if (_failure != null) setState(() => _failure = null);
    final previous = _engine;
    if (previous != null) {
      setState(() => _engine = null);
      await WidgetsBinding.instance.endOfFrame;
      await previous.close().catchError((Object _) {});
    }
    ReaderEngine? opening;
    try {
      final needsDetail = _book.file.isEmpty;
      final book = needsDetail ? await session.detail(_book) : _book;
      final streaming = widget.streamComic && !session.downloaded(book);
      var ready = streaming ? book : await session.downloadBook(book);
      if (!mounted || _closing) return;
      if (widget.startAt case final Json start) {
        ready = ready.withState({'locator': start});
      } else if (!widget.restart && widget.chapter == null) {
        final resume = await session.readingResume(ready);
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
        if (!mounted || _closing) return;
        final engine = ComicEngine(
          book: ready,
          controls: _controls,
          changed: _changed,
          streaming: streaming,
          preferencesChanged: (layout, direction) async {
            try {
              await session.local.setSetting(
                _account,
                '$prefix.pages',
                layout.name,
              );
              await session.local.setSetting(
                _account,
                '$prefix.direction',
                direction.name,
              );
            } catch (_) {
              if (mounted) {
                setState(() => _notice = 'Could not save the comic settings.');
              }
            }
          },
          layout: ComicLayout.saved(pages, legacy),
          direction: ComicDirection.values.firstWhere(
            (value) => value.name == direction,
            orElse: () => ComicDirection.publication,
          ),
        );
        opening = engine;
        await engine.open(
          file: file,
          api: session.api,
          restart: widget.restart,
        );
      } else if (ready.pdf) {
        final key = 'pdf.${ready.id}.layout';
        final layout = await session.local.setting(_account, key);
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
        await engine.open(file!, widget.chapter, widget.restart);
      } else {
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
        await engine.open(
          file!,
          _readerColors,
          session.reading,
          _textScale,
          MediaQuery.sizeOf(context),
          widget.chapter,
          widget.restart,
        );
        await engine.setHighlights(session.highlights(ready.id), _readerColors);
      }
      if (!mounted || _closing) {
        await opening.close();
        return;
      }
      setState(() {
        _book = ready;
        _locator = widget.restart || widget.chapter != null
            ? null
            : ready.locator;
        _engine = opening;
      });
      if (opening is ComicEngine) opening.report();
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

  void _updateSystemBars() {
    final mode = _controls.value
        ? SystemUiMode.edgeToEdge
        : SystemUiMode.immersiveSticky;
    unawaited(SystemChrome.setEnabledSystemUIMode(mode));
  }

  void _applyPreferences() {
    _refreshHighlights();
    _appliedReading = session.reading;
    unawaited(
      _engine
          ?.preferences(_readerColors, session.reading, _textScale)
          .catchError((Object _) {
            if (mounted) {
              setState(() => _notice = 'Could not apply the reading settings.');
            }
          }),
    );
  }

  void _refreshHighlights() {
    final engine = _engine;
    if (mounted && !_closing && engine is EpubEngine) {
      unawaited(
        engine.setHighlights(session.highlights(_book.id), _readerColors),
      );
    }
  }

  Future<void> _selection(String action, Json locator, String? text) async {
    final quote = highlightQuote(locator);
    final selected = quote.isEmpty ? text ?? '' : quote;
    if (selected.trim().isEmpty) return;
    if (action == 'copy') {
      await Clipboard.setData(ClipboardData(text: selected));
      return;
    }
    final anchor = {
      ...locator,
      'text': {...?(locator['text'] as Json?), 'highlight': selected},
    };
    await _saveHighlight(anchor, edit: action == 'note');
  }

  Future<void> _highlightTapped(String id) async {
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
    SyncRecord? record,
  }) async {
    if (!mounted || _closing) return;
    try {
      final data = edit
          ? await editHighlight(context, locator: locator, record: record)
          : {'locator': locator, 'color': 'paper', 'note': ''};
      if (data != null && mounted && !_closing) {
        await session.saveHighlight(
          _book,
          record?.id ?? newHighlightId(),
          data,
          after: record?.updatedAt ?? 0,
        );
      }
    } catch (_) {
      if (mounted && !_closing) {
        setState(() => _notice = 'Could not save this highlight.');
      }
    }
  }

  void _changed(Json locator) {
    if (!mounted || _closing || _failure != null) return;
    _sampleReadingSpeed(locatorPosition(locator));
    final before = _locator;
    final moved =
        !sameReadingPage(before, locator) ||
        (before?['locations'] as Json?)?['progression'] !=
            (locator['locations'] as Json?)?['progression'];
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
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 275), _flush);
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
      _flushAndSync();
    }
  }

  @override
  void dispose() {
    _closing = true;
    _flushAndSync();
    session.syncUpdates.removeListener(_refreshHighlights);
    session.removeListener(_sessionChanged);
    WidgetsBinding.instance.removeObserver(this);
    _controls.removeListener(_updateSystemBars);
    _controls.dispose();
    unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
    unawaited(_engine?.close().catchError((Object _) {}));
    super.dispose();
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
      'Monterrey reader 1.0.0',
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

  void _contents() {
    final engine = _engine;
    if (engine == null) return;
    showModalBottomSheet<void>(
      context: _ctx,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (context) => SafeArea(
        child: SizedBox(
          height: MediaQuery.sizeOf(context).height * 0.64,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
            children: [
              Text('Contents', style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 10),
              ChapterRows(
                chapters: _book.contents,
                position: _position,
                onSelected: (chapter) {
                  Navigator.pop(context);
                  unawaited(_navigate(() => engine.jump(chapter)));
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _search(EpubEngine engine) async {
    final target = await showModalBottomSheet<Locator>(
      context: _ctx,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => BookSearchSheet(search: engine.search),
    );
    if (target == null || !mounted) return;
    try {
      await engine.showSearchResult(target, _readerColors);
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
    final open = _sidebarOpen && _wide(context);
    final engine = _engine;
    return PopScope(
      canPop: !open,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) setState(() => _sidebarOpen = false);
      },
      child: Row(
        // Full height: the sidebar's surface runs under the status bar too.
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(child: page),
          if (open)
            SizedBox(
              width: 340,
              child: ReadingSettingsSheet(
                session: session,
                appNight: _appNight,
                comic: engine is ComicEngine ? engine : null,
                pdf: engine is PdfEngine ? engine : null,
                epub: engine is EpubEngine ? engine : null,
                onClose: () => setState(() => _sidebarOpen = false),
              ),
            ),
        ],
      ),
    );
  }

  void _settings() {
    final engine = _engine;
    if (_wide(_ctx)) {
      setState(() => _sidebarOpen = !_sidebarOpen);
      return;
    }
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
      data: session.reading.theme(
        night: _appNight,
        highContrast: _highContrast,
      ),
      child: Builder(builder: _page),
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
    return _withSidebar(
      context,
      Scaffold(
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
                child: engine.view(),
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
            // Warmth: an amber wash over the page (pointer events pass through).
            if (session.reading.warmthTint case final Color tint)
              Positioned.fill(
                child: IgnorePointer(child: ColoredBox(color: tint)),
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
                        if (engine is EpubEngine)
                          IconButton(
                            icon: const Icon(Icons.search),
                            tooltip: 'Search in book',
                            onPressed: () => _search(engine),
                          ),
                        if (engine != null && _book.contents.isNotEmpty)
                          IconButton(
                            icon: const Icon(Icons.list),
                            tooltip: 'Contents',
                            onPressed: _contents,
                          ),
                        if (engine != null)
                          TextButton(
                            onPressed: _settings,
                            child: engine is ComicEngine || engine is PdfEngine
                                ? const Icon(
                                    Icons.tune,
                                    semanticLabel: 'Reading settings',
                                  )
                                : Text(
                                    'Aa',
                                    style: PaperText.readerAa.copyWith(
                                      color: c.textTertiary,
                                    ),
                                    semanticsLabel: 'Reading settings',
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
                  ColoredBox(
                    color: _book.paged ? c.bg.withValues(alpha: 0.94) : c.bg,
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(
                        gutter,
                        0,
                        gutter,
                        inset.bottom + 12,
                      ),
                      child: _footer(engine),
                    ),
                  ),
                ),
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
                child: _readerPrompt(
                  'You reached the last page.',
                  primary: 'Mark as finished',
                  secondary: 'Later',
                  onPrimary: _markFinished,
                  onSecondary: () => setState(() => _finishPrompt = false),
                ),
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
  }

  Widget _readerPrompt(
    String message, {
    required String primary,
    required String secondary,
    required VoidCallback? onPrimary,
    required VoidCallback? onSecondary,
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

  Widget _chrome(Widget child) => ValueListenableBuilder(
    valueListenable: _controls,
    child: child,
    builder: (context, visible, child) => IgnorePointer(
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
    ),
  );

  Widget _footer(ReaderEngine engine) {
    final c = _ctx.colors;
    final total = engine.pageCount;
    if (total <= 0) return const SizedBox.shrink();
    final page = (_dragging ?? _position).clamp(1, total);
    final chapter = _book.chapterAt(page);
    final minutes = _book.chapterMinutes(page, session.wordsPerMinute);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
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
              unawaited(_navigate(() => engine.seek(value.round())));
            },
          ),
        ),
        Row(
          children: [
            Expanded(
              child: Text(
                'Page $page of $total',
                style: PaperText.status.copyWith(color: c.textTertiary),
              ),
            ),
            if (_book.countsPages)
              Text(
                total - page == 1
                    ? '1 page left'
                    : '${total - page} pages left',
                style: PaperText.status.copyWith(color: c.textTertiary),
              )
            else if (minutes != null)
              Text(
                '$minutes min left in chapter',
                style: PaperText.status.copyWith(color: c.textTertiary),
              ),
          ],
        ),
      ],
    );
  }
}
