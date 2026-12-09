import 'dart:async';
import 'dart:io';

import 'package:flutter_readium/flutter_readium.dart' hide Chapter;
import 'package:material_ui/material_ui.dart';

import '../data/api.dart';
import '../data/models.dart';
import '../data/reading_settings.dart';
import '../theme/paper_theme.dart';
import 'page_turns.dart';
import 'pdf_position.dart';
import 'reader_engine.dart';
import 'tap_zones.dart';

enum PdfPageLayout {
  paginated('Page turns', PDFLayout.paginated),
  scroll('Vertical scrolling', PDFLayout.scrollVertical);

  const PdfPageLayout(this.label, this.readium);
  final String label;
  final PDFLayout readium;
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
    this.pageTurn = slidingTurns,
  });

  final Book book;
  final ValueNotifier<bool> controls;
  final ValueChanged<Json> changed;
  final ValueChanged<Object> failed;
  final ValueChanged<PdfPageLayout> layoutChanged;

  /// How a page turns on a tap (TAB-4). Readium's iOS PDF navigator never
  /// slides, so this only changes Android.
  final ValueGetter<PageTurn> pageTurn;
  final _viewKey = GlobalKey();
  PdfPageLayout layout;
  final _readium = FlutterReadium();
  final _subscriptions = <StreamSubscription<Object?>>[];
  late Publication _publication;
  Locator? _initial;
  bool _opened = false;
  bool _ready = false;
  int? _page;

  PDFPreferences get _preferences => PDFPreferences(
    layout: layout.readium,
    fit: PDFFit.page,
    spread: PDFSpread.auto,
    offsetFirstPage: true, // the cover stands alone, as in print
    pageSpacing: 8,
  );

  Future<void> open(File file, Chapter? chapter, bool restart) async {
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

  final _shown = Completer<void>();

  @override
  Future<void> get shown => _shown.future;

  @override
  bool get rtl => book.rtl;

  @override
  bool get tapTurns => layout == PdfPageLayout.paginated;

  @override
  Widget view() {
    final reader = ReadiumReaderWidget(
      key: _viewKey,
      publication: _publication,
      initialLocator: _initial,
      shouldShowControls: controls,
      loadingWidget: const Center(child: CircularProgressIndicator()),
    );
    // Readium's Android PDF navigator doesn't turn pages on a tap, and on iOS
    // flutter_readium 0.10.1 drops the adapter that would (PDFReaderView
    // doesn't keep it, and it unbinds itself when freed). So the same rule is
    // added here on both (TAB-1, TAB-4). Always wrapped, so changing the
    // layout doesn't rebuild the native view.
    return TapTurns(rtl: rtl, turn: _turn, child: reader);
  }

  void _turn(bool forward) {
    if (!tapTurns) return; // scrolling: a tap only shows the controls
    controls.value = false;
    final view = _viewKey.currentContext;
    unawaited(
      turnReadium(
        _readium,
        view,
        forward: forward,
        animated: turnSlides(view, pageTurn()),
      ).catchError((Object _) {}),
    );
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
    _readium.setDefaultPDFPreferences(_preferences);
    if (_ready) await _readium.setPDFPreferences(_preferences);
  }

  /// Page colours and type don't apply: a PDF is drawn as it was made.
  @override
  Future<void> preferences(
    PaperColors colors,
    ReadingSettings settings,
    double textScale,
  ) async {}

  @override
  Future<void> close() async {
    for (final subscription in _subscriptions) {
      await subscription.cancel();
    }
    if (_opened) await _readium.closePublication();
  }
}
