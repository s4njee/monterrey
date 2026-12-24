import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_readium/flutter_readium.dart' hide Chapter;
import 'package:material_ui/material_ui.dart';

import '../data/api.dart';
import '../data/models.dart';
import '../data/reading_settings.dart';
import '../data/sync_journal.dart';
import '../theme/paper_theme.dart';
import '../ui/highlight_style.dart';
import 'page_turns.dart';
import 'pencil.dart';
import 'device_voice.dart';
import 'pdf_aloud.dart';
import 'pdf_colours.dart';
import 'pdf_crop.dart';
import 'pdf_position.dart';
import 'read_aloud.dart';
import 'reader_engine.dart';
import 'reading_aids.dart';
import 'tap_zones.dart';

enum PdfPageLayout {
  paginated('Page turns', PDFLayout.paginated),
  scroll('Vertical scrolling', PDFLayout.scrollVertical);

  const PdfPageLayout(this.label, this.readium);
  final String label;
  final PDFLayout readium;
}

/// How a page fits the screen (B6.2), where there's a choice ([PdfEngine.fits]).
enum PdfPageFit {
  page('Whole page', PDFFit.page),
  width('Fit width', PDFFit.width);

  const PdfPageFit(this.label, this.readium);
  final String label;
  final PDFFit readium;
}

/// A page drawn small, as RGBA.
class PdfPicture {
  const PdfPicture(this.width, this.height, this.pixels);

  final int width;
  final int height;
  final Uint8List pixels;

  /// How bright each pixel is.
  Uint8List get light {
    final light = Uint8List(width * height);
    for (var i = 0; i < light.length; i++) {
      light[i] = (pixels[i * 4] + pixels[i * 4 + 1] + pixels[i * 4 + 2]) ~/ 3;
    }
    return light;
  }
}

/// PDFs through Readium's PDF navigator (PDFKit on iOS, Pdfium on Android),
/// backlog F1.1. Positions are pages, saved in the same shape as the web
/// reader's, so either picks up where the other left off.
class PdfEngine extends ChangeNotifier implements ReaderEngine {
  PdfEngine({
    required this.book,
    required this.controls,
    required this.changed,
    required this.failed,
    required this.layout,
    required this.layoutChanged,
    this.fit = PdfPageFit.page,
    this.fitChanged,
    this.crop,
    this.cropChanged,
    this.selected,
    this.highlightTapped,
    this.ownLookUp = false,
    this.pageTurn = slidingTurns,
    this.tapZones = usualTaps,
  });

  final Book book;
  final ValueNotifier<bool> controls;
  final ValueChanged<Json> changed;
  final ValueChanged<Object> failed;
  final ValueChanged<PdfPageLayout> layoutChanged;
  final ValueChanged<PdfPageFit>? fitChanged;
  final ValueChanged<PdfCrop>? cropChanged;

  /// Something chosen for selected text, as for an EPUB: what, and where.
  final void Function(String action, Json locator, String? text)? selected;
  final ValueChanged<String>? highlightTapped;

  /// iOS: Look up is the app's own, with dictionaries or kept words (B4.6).
  final bool ownLookUp;

  /// How a page turns on a tap (TAB-4). Readium's iOS PDF navigator never
  /// slides, so this only changes Android.
  final ValueGetter<PageTurn> pageTurn;

  /// What a tap at the sides does (B5.3).
  final ValueGetter<TapZones> tapZones;
  final _viewKey = GlobalKey();
  PdfPageLayout layout;
  PdfPageFit fit;

  /// The margins to crop (B6.4), found or set by hand; null until it's asked.
  PdfCrop? crop;
  String? _path;

  /// The dark pages' colours (B6.3), or null for pages as made.
  List<double>? _colours;

  /// The colour around the pages.
  Color _around = const Color(0xFFFFFFFF);
  Color _ink = const Color(0xFF000000);

  /// What the plugin doesn't pass on: MainActivity.kt, AppDelegate.swift.
  static const _native = MethodChannel('dev.monterrey/pdf');

  /// Whether there's a choice of fit. Android's pages turn at either and its
  /// column fills the width. PDFKit on iOS is the other way round: a page that
  /// turns is always whole (it would open halfway down).
  bool get fits => Platform.isIOS ? !tapTurns : tapTurns;

  PdfPageFit get _shownFit =>
      fits ? fit : (tapTurns ? PdfPageFit.page : PdfPageFit.width);

  Future<void> _tellLook() async {
    try {
      await _native.invokeMethod<void>('look', {
        'fit': tapTurns ? fit.name : 'scroll',
        'colours': _colours, // Android
        'page': _colours == null ? null : _around.toARGB32(), // iOS
        'ink': _colours == null ? null : _ink.toARGB32(),
        'around': _around.toARGB32(),
        'whole': _shownFit == PdfPageFit.page, // iOS
        'crop': (crop?.on ?? false) ? crop!.toJson() : null,
      });
    } on MissingPluginException {
      // Tests.
    }
  }

  /// Whether text can be selected and read here: Android before 12, or without
  /// its later updates, has no way to.
  bool textKnown = Platform.isIOS;

  Future<void> _openText(String path) async {
    _path = path;
    try {
      _native.setMethodCallHandler((call) async {
        if (call.method != 'selected') return;
        final picked = call.arguments as Map;
        final page = picked['page'] as int;
        selected?.call(
          picked['action'] as String,
          pdfPassage(
            page,
            pageCount,
            rects: [
              for (final line in picked['rects'] as List)
                (line as List).cast<double>(),
            ],
            text: picked['text'] as String,
            before: picked['before'] as String? ?? '',
            after: picked['after'] as String? ?? '',
          ),
          picked['text'] as String,
        );
      });
      textKnown =
          await _native.invokeMethod<bool>('open', {
            'path': path,
            'actions': [
              {'id': 'quote', 'title': 'Quote'},
              {'id': 'note', 'title': 'Note'},
              if (Platform.isAndroid || ownLookUp)
                {'id': 'lookup', 'title': 'Look up'},
              if (Platform.isAndroid) {'id': 'translate', 'title': 'Translate'},
              {'id': 'search', 'title': 'Search in book'},
              if (Platform.isAndroid) {'id': 'copy', 'title': 'Copy'},
            ],
          }) ??
          false;
    } on MissingPluginException {
      // Tests.
    }
  }

  List<(String, int)>? _marks;
  List<Json> _highlights = const [];

  /// The mark on the sentence being read aloud (B15.5).
  Json? _spoken;
  static const _spokenId = 'read-aloud';
  static const _spokenTint = Color(0x66E0A04A);

  Future<void> _sendMarks() async {
    try {
      await _native.invokeMethod<void>('marks', {
        'marks': [..._highlights, ?_spoken],
      });
    } on MissingPluginException {
      // Tests.
    }
  }

  /// Turns to a sentence's page and marks it there; null takes the mark away.
  Future<void> _showSpoken(PdfSentence? said) async {
    if (said == null) {
      if (_spoken == null) return;
      _spoken = null;
      return _sendMarks();
    }
    if (said.page != page) await seek(said.page);
    final lines = said.start == null
        ? null
        : await _native.invokeListMethod<Object?>('lines', {
            'page': said.page,
            'start': said.start,
            'end': said.end,
          });
    _spoken = {
      'id': _spokenId,
      'page': said.page,
      'colour': _spokenTint.toARGB32(),
      'underline': false,
      'rects': lines ?? const <Object?>[],
    };
    await _sendMarks();
  }

  /// Reads the pages aloud, or null when their text isn't known here. [words]
  /// is a page's text, from the file or the server.
  ReadAloud aloud({
    required Future<String> Function(int page) words,
    required AloudChoices choices,
    required String? deviceLanguage,
  }) => SentenceAloud<PdfSentence>(
    source: PdfSentences(
      total: pageCount,
      here: () => page,
      text: words,
      shown: _showSpoken,
      chapterOf: (page) => book.chapterAt(page)?.start,
    ),
    device: DeviceVoice(),
    title: book.title,
    author: book.author,
    language: book.language,
    choices: choices,
    deviceLanguage: deviceLanguage,
  );

  /// Draws the book's highlights that say where on their page they are (B6.5).
  Future<void> setHighlights(List<SyncRecord> records) async {
    // Drawing them again draws the page again (B16.9).
    final marks = [for (final r in records) (r.id, r.updatedAt)];
    if (listEquals(marks, _marks)) return;
    _marks = marks;
    _highlights = [
      for (final record in records)
        if (record.value['locator'] case final Json locator
            when pdfRects(locator).isNotEmpty)
          {
            'id': record.id,
            'page': pdfPage(locator, pageCount) ?? 0,
            'colour': switch (record.value['color'] as String? ?? 'paper') {
              final color when record.value['style'] == 'underline' =>
                pdfHighlightLine(color),
              final color => pdfHighlightTint(color),
            }.toARGB32(),
            'underline': record.value['style'] == 'underline',
            'rects': pdfRects(locator),
          },
    ];
    await _sendMarks();
  }

  /// A tap on a highlight opens it, and one beside selected text lets go of it.
  Future<bool> _claimed(Offset at) async {
    try {
      final id = await _native.invokeMethod<String>('tap', {
        'x': at.dx,
        'y': at.dy,
      });
      if (id == null || id == _spokenId) return false;
      if (id.isNotEmpty) highlightTapped?.call(id);
      return true;
    } on MissingPluginException {
      return false;
    }
  }

  /// A page's text line by line, empty for a scan, or null when it can't be
  /// read here (B6.7).
  Future<String?> pageText(int page) async {
    try {
      return await _native.invokeMethod<String>('text', {'page': page});
    } on MissingPluginException {
      return null;
    }
  }

  /// Pages drawn [width] pixels wide, whole and as made.
  Future<List<PdfPicture?>> pictures(List<int> pages, int width) async {
    final drawn = await _native.invokeListMethod<Object?>('draw', {
      'path': _path,
      'pages': pages,
      'width': width,
    });
    return [
      for (final page in drawn ?? const <Object?>[])
        if (page case final Map<Object?, Object?> page)
          PdfPicture(
            page['width']! as int,
            page['height']! as int,
            page['pixels']! as Uint8List,
          )
        else
          null,
    ];
  }

  /// Finds the text area of the odd and the even pages (B6.4).
  Future<PdfCrop> findCrop() async {
    final pages = cropSample(pageCount);
    final drawn = await pictures(pages, cropReadWidth);
    final inks = await compute(_inks, drawn);
    return PdfCrop.find({
      for (final (i, page) in pages.indexed)
        if (i < inks.length && drawn[i] != null) page: inks[i],
    });
  }

  static List<PageInk?> _inks(List<PdfPicture?> pages) => [
    for (final page in pages)
      page == null ? null : inkBox(page.light, page.width, page.height),
  ];

  Future<void> setCrop(PdfCrop value) async {
    crop = value;
    notifyListeners();
    cropChanged?.call(value);
    await _tellLook();
  }

  final _readium = FlutterReadium();
  final _subscriptions = <StreamSubscription<Object?>>[];
  late Publication _publication;
  Locator? _initial;
  bool _opened = false;
  bool _ready = false;
  int? _page;

  PDFPreferences get _preferences => PDFPreferences(
    layout: layout.readium,
    fit: _shownFit.readium,
    spread: PDFSpread.auto,
    offsetFirstPage: true, // the cover stands alone, as in print
    pageSpacing: 8,
  );

  Future<void> open(File file, Chapter? chapter, bool restart) async {
    await _tellLook();
    await _openText(file.path);
    _readium.setDefaultPDFPreferences(_preferences);
    _publication = await _readium.openPublication(file.path);
    _opened = true;
    final start = chapter != null && chapter.start > 0
        ? chapter.start
        : restart
        ? null
        : pdfPage(book.locator, pageCount);
    _initial = start == null ? null : _at(start);
    _subscriptions.add(_readium.onErrorEvent.listen(failed));
    _subscriptions.add(
      _readium.onReaderStatusChanged.listen((status) {
        if (status != ReadiumReaderStatus.ready) return;
        _ready = true;
        if (!_shown.isCompleted) _shown.complete();
        // As for EPUBs: the navigator takes preferences once it's ready.
        unawaited(_readium.setPDFPreferences(_preferences).catchError(failed));
      }),
    );
    _subscriptions.add(
      _readium.onTextLocatorChanged.listen((locator) {
        final page = pdfPage(locator.toJson(), pageCount);
        if (page == null || page == _page) return;
        _page = page;
        changed(pdfLocator(page, pageCount));
      }),
    );
  }

  /// A locator for [page] in Readium's own terms: its href for the file.
  Locator _at(int page) {
    final link = _publication.readingOrder.firstOrNull;
    return Locator(
      href: link?.href ?? pdfHref,
      type: link?.type ?? 'application/pdf',
      locations: Locations(
        position: page,
        fragments: ['page=$page'],
        totalProgression: page / pageCount,
      ),
    );
  }

  @override
  int get pageCount => book.pageCount;

  /// The page being read.
  int get page => _page ?? 1;

  final _shown = Completer<void>();

  @override
  Future<void> get shown => _shown.future;

  @override
  bool get rtl => book.rtl;

  @override
  bool get tapTurns => layout == PdfPageLayout.paginated;

  @override
  bool get turning => false;

  /// Readium keeps its own pages.
  @override
  void freeMemory() {}

  @override
  bool get wheelTurns => tapTurns;

  @override
  Widget view() {
    final reader = ReadiumReaderWidget(
      key: _viewKey,
      publication: _publication,
      initialLocator: _initial,
      shouldShowControls: controls,
      // Without this the book's text is hidden from VoiceOver and TalkBack (B15.1).
      allowScreenReaderNavigation: true,
      loadingWidget: const Center(child: CircularProgressIndicator()),
    );
    // Readium's Android PDF navigator doesn't turn pages on a tap, and on iOS
    // flutter_readium 0.10.1 drops the adapter that would (PDFReaderView
    // doesn't keep it, and it unbinds itself when freed). So the same rule is
    // added here on both (TAB-1, TAB-4). Always wrapped, so changing the
    // layout doesn't rebuild the native view.
    return TapTurns(
      rtl: rtl,
      zones: tapZones,
      controls: controls,
      turn: _tapped,
      claim: _claimed,
      child: PencilDrags(told: _pencil, child: reader),
    );
  }

  /// A pencil dragged over the text highlights it (B7.5). What it chose comes
  /// back as selected text does, as 'pencil'.
  Future<bool> _pencil(PencilStep step, Offset at) async =>
      await _native.invokeMethod<bool>('pencil', {
        'step': step.name,
        'x': at.dx,
        'y': at.dy,
      }) ??
      false;

  void _tapped(bool forward) {
    if (!tapTurns) return; // scrolling: a tap only shows the controls
    controls.value = false;
    unawaited(turn(forward).catchError((Object _) {}));
  }

  @override
  Future<void> turn(bool forward) async {
    final context = _viewKey.currentContext;
    return PageFade.turn(context, pageTurn(), () => _turnNow(forward));
  }

  @override
  bool get rolls => false;

  @override
  Future<Rolling> roll(double pace) async => Rolling.off;

  Future<void> _turnNow(bool forward) async {
    final animated = turnSlides(_viewKey.currentContext, pageTurn());
    // Android: Readium would leave a whole page at the side of the screen.
    if (Platform.isAndroid &&
        await _native.invokeMethod<bool>('turn', {
              // A book Readium reads right to left has its pages the other way.
              'forward':
                  forward !=
                  (_publication.metadata.readingProgression ==
                      ReadingProgression.rtl),
              'animated': animated,
            }) ==
            true) {
      return;
    }
    return turnReadium(
      _readium,
      _viewKey.currentContext,
      forward: forward,
      animated: animated,
    );
  }

  @override
  Future<void> toChapterEdge(int position, {required bool end}) {
    final (first, last) = chapterPages(book, position, pageCount);
    return seek(end ? last : first);
  }

  @override
  Future<void> seek(int page) async {
    if (!await _readium.goToLocator(_at(page.clamp(1, pageCount)))) {
      throw const AppError('This page could not be opened.');
    }
  }

  @override
  Future<void> goTo(Json locator) async {
    final page = pdfPage(locator, pageCount);
    if (page == null) {
      throw const AppError('This reading position could not be opened.');
    }
    await seek(page);
  }

  @override
  Future<void> jump(Chapter chapter) async {
    if (chapter.start < 1) {
      throw const AppError('This chapter could not be opened.');
    }
    await seek(chapter.start);
  }

  Future<void> setLayout(PdfPageLayout value) async {
    if (value == layout) return;
    layout = value;
    notifyListeners();
    layoutChanged(value);
    await _apply();
  }

  Future<void> setFit(PdfPageFit value) async {
    if (value == fit) return;
    fit = value;
    notifyListeners();
    fitChanged?.call(value);
    await _apply();
  }

  Future<void> _apply() async {
    await _tellLook();
    _readium.setDefaultPDFPreferences(_preferences);
    if (_ready) await _readium.setPDFPreferences(_preferences);
  }

  /// Type doesn't apply: a PDF is drawn as it was made. A dark theme can darken
  /// its pages (B6.3).
  @override
  Future<void> preferences(
    PaperColors colors,
    ReadingSettings settings,
    double textScale,
  ) async {
    final colours = settings.darkPdf
        ? darkPdfColours(colors.bg, colors.ink)
        : null;
    if (listEquals(colours, _colours) && colors.bg == _around) return;
    _colours = colours;
    _around = colors.bg;
    _ink = colors.ink;
    await _tellLook();
  }

  @override
  Future<void> close() async {
    for (final subscription in _subscriptions) {
      await subscription.cancel();
    }
    if (_opened) await _readium.closePublication();
    try {
      _native.setMethodCallHandler(null);
      await _native.invokeMethod<void>('close');
    } on MissingPluginException {
      // Tests.
    }
  }
}
