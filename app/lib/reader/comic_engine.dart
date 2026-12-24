import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../data/api.dart';
import '../data/models.dart';
import '../data/streamed_comics.dart';
import '../data/reading_settings.dart';
import '../theme/paper_theme.dart';
import '../theme/tokens.g.dart';
import 'comic_edges.dart';
import 'comic_fit.dart';
import 'page_look.dart';
import 'panels.dart';
import 'comic_source.dart';
import 'page_turns.dart';
import 'reader_engine.dart';
import 'reading_aids.dart';
import 'spreads.dart';
import 'tap_zones.dart';

export 'comic_edges.dart' show ComicBackground;
export 'page_look.dart' show PageLook;
export 'comic_fit.dart' show ComicFit;
export 'spreads.dart' show ComicLayout, WidePages;

enum ComicDirection {
  publication('From ComicInfo'),
  ltr('Left to right'),
  rtl('Right to left');

  const ComicDirection(this.label);
  final String label;
}

/// Where a direction chosen for one volume is kept for the rest of its series
/// (B8.5); null for a comic in no series.
String? comicSeriesKey(Book book) {
  final series = book.series.trim().toLowerCase();
  return series.isEmpty ? null : 'comic.series.${book.libraryId}.$series';
}

/// The direction a comic opens in: its own choice, else its series', else
/// what the book says.
ComicDirection comicDirection(String? own, String? series) {
  ComicDirection? named(String? name) =>
      ComicDirection.values.where((value) => value.name == name).firstOrNull;
  final mine = named(own);
  if (mine != null && mine != ComicDirection.publication) return mine;
  return named(series) ?? ComicDirection.publication;
}

/// The layout and fit a comic opens with: its own, else its series' (B8.1),
/// else Auto and the whole page.
(ComicLayout, ComicFit) comicOpening({
  String? pages,
  String? legacy,
  String? fit,
  String? seriesPages,
  String? seriesFit,
}) => (
  ComicLayout.saved(pages ?? (legacy == null ? seriesPages : null), legacy),
  ComicFit.saved(fit ?? seriesFit),
);

class ComicEngine extends ChangeNotifier implements ReaderEngine {
  ComicEngine({
    required this.book,
    required this.controls,
    required this.changed,
    required this.preferencesChanged,
    required this.layout,
    required this.direction,
    required this.streaming,
    this.pageTurn = slidingTurns,
    this.tapZones = usualTaps,
    this.background = ComicBackground.theme,
    this.trim = false,
    this.framingChanged,
    this.fit = ComicFit.page,
    this.fitChanged,
    Set<int>? shifts,
    this.wide = WidePages.whole,
    this.spreadsChanged,
    this.strip,
    this.stripChanged,
    this.look = PageLook.plain,
    this.lookChanged,
    this.panelMode = false,
    this.panelModeChanged,
  }) : shifts = shifts ?? {};

  final Book book;
  final ValueNotifier<bool> controls;
  final ValueChanged<Json> changed;
  final void Function(ComicLayout, ComicDirection) preferencesChanged;
  final bool streaming;

  /// How a page turns on a tap (TAB-4).
  final ValueGetter<PageTurn> pageTurn;

  /// What a tap at the sides does (B5.3).
  final ValueGetter<TapZones> tapZones;
  ComicLayout layout;
  ComicDirection direction;

  /// Pages the pairs are shifted at, and what a wide page shown alone does
  /// (B8.8).
  Set<int> shifts;
  WidePages wide;
  final void Function(Set<int>, WidePages)? spreadsChanged;

  /// Whether pages are shown in pairs now, as the view last laid them out.
  bool paired = false;

  /// The pages on the screen, counted from 1.
  List<int> get shownPages {
    if (!paired) return [_index + 1];
    return [for (final page in _groupOf(_index)) page + 1];
  }

  /// The pages shown together with [index], in pairs.
  List<int> _groupOf(int index) {
    if (_grouped != shifts || _groups.isEmpty) {
      _grouped = shifts;
      _groups = {
        for (final group in comicGroups(
          [for (final page in pages) page.spread],
          true,
          shifts: shifts,
        ))
          for (final page in group) page: group,
      };
    }
    return _groups[index] ?? [index];
  }

  Set<int>? _grouped;
  Map<int, List<int>> _groups = const {};

  /// Shift by one page, from the pages shown.
  void toggleShift() {
    shifts = {...shiftAt(shifts, _index)};
    _viewVersion++;
    spreadsChanged?.call(shifts, wide);
    notifyListeners();
  }

  void setWide(WidePages value) {
    if (wide == value) return;
    wide = value;
    _viewVersion++;
    spreadsChanged?.call(shifts, wide);
    notifyListeners();
  }

  /// A page's shape as shown: trimmed, if it is.
  double shownAspect(int index) {
    final found = edges.value[index];
    if (trim && found != null && found.trims) return found.trimmedAspectRatio;
    return aspectOf(index);
  }

  /// How a page fits the screen (B8.1).
  ComicFit fit;
  final ValueChanged<ComicFit>? fitChanged;

  /// Behind the pages, and whether plain borders are hidden (B8.7).
  ComicBackground background;
  bool trim;
  final void Function(ComicBackground, bool)? framingChanged;

  /// The pages' edges, read as their images arrive while they are wanted.
  final edges = ValueNotifier<Map<int, PageEdges>>(const {});
  late List<ComicPage> pages;
  late ComicBytes _read;

  /// A page's small picture straight from the server, when streaming.
  ComicBytes? _thumbBytes;
  final _thumbs = <int, ComicThumb>{};
  ComicArchive? _archive;
  int _index = 0;
  int _viewVersion = 0;

  /// The page shown, for the colour behind it.
  late final _at = ValueNotifier(_index);

  /// The files of the pages near the one shown, asked for and arrived. Those
  /// that have arrived show in the frame they're built: a turn without the
  /// slide (TAB-4) doesn't flash an empty page.
  final _files = <int, Future<Uint8List>>{};
  final _arrived = <int, Uint8List>{};

  /// The images made of them that may be held decoded.
  final _decoded = <int, Set<ImageProvider>>{};

  /// How wide a page is asked for from the server.
  static const _streamed = 1600;

  /// The widest a page is decoded, zoomed.
  static const _widest = 3200;

  /// The view's size and the screen's pixels to a point, once laid out.
  Size? _view;
  double _ratio = 1;

  @override
  bool get tapTurns => mode != ComicLayout.scroll;

  @override
  bool get rolls => mode == ComicLayout.scroll;

  @override
  Future<Rolling> roll(double pace) async =>
      _viewport?.roll(pace) ?? Rolling.off;

  @override
  bool get wheelTurns => tapTurns && !(_viewport?._panning ?? false);

  /// A webtoon: one long strip, which Auto scrolls (B8.2).
  bool webtoon = false;

  /// The layout shown: the one chosen, with Auto scrolling a webtoon.
  ComicLayout get mode =>
      layout == ComicLayout.auto && webtoon ? ComicLayout.scroll : layout;

  /// A vertical strip's share of the width, in percent, once chosen.
  int? strip;
  final ValueChanged<int>? stripChanged;

  /// Panel by panel (B8.11): a tap moves to the next panel of a page shown
  /// alone, once its panels are found.
  bool panelMode;
  final ValueChanged<bool>? panelModeChanged;

  /// The panels found on each page read so far, in reading order; an empty
  /// list for a page shown whole.
  final panels = ValueNotifier<Map<int, List<Crop>>>({});

  void setPanelMode(bool value) {
    if (panelMode == value) return;
    panelMode = value;
    if (value) _readAllPanels();
    _viewVersion++;
    panelModeChanged?.call(value);
    notifyListeners();
  }

  void _readAllPanels() {
    for (final index in _files.keys.toList()) {
      unawaited(
        _read(pages[index])
            .then((bytes) => _readPanels(index, bytes), onError: (Object _) {}),
      );
    }
  }

  Future<void> _readPanels(int index, Uint8List bytes) async {
    if (panels.value.containsKey(index)) return;
    final reading = rtl;
    final found = await readPanels(bytes, reading);
    if (_closed || reading != rtl || panels.value.containsKey(index)) return;
    panels.value = {...panels.value, index: found};
  }

  /// Brightness, contrast, sharpness and greyscale (B8.10).
  PageLook look;
  final ValueChanged<PageLook>? lookChanged;

  void setLook(PageLook value) {
    if (look == value) return;
    final resharpen = look.sharpness != value.sharpness;
    look = value;
    if (resharpen) {
      // The pages are decoded again, sharpened as now chosen.
      _decoded.keys.toList().forEach(_forget);
      _viewVersion++;
    }
    lookChanged?.call(value);
    notifyListeners();
  }

  void setStrip(int value) {
    if (strip == value) return;
    strip = value;
    _viewVersion++;
    stripChanged?.call(value);
    notifyListeners();
  }

  /// Flutter draws the pages itself, so they show as soon as the view does.
  @override
  Future<void> get shown => Future.value();

  @override
  bool get rtl => switch (direction) {
    ComicDirection.publication => book.rtl,
    ComicDirection.ltr => false,
    ComicDirection.rtl => true,
  };

  Future<void> open({
    File? file,
    MonterreyApi? api,
    StreamedPages? streamed,
    required bool restart,
  }) async {
    if (streamed != null) {
      pages = streamed.pages;
      _read = streamed.read(_streamed);
      _thumbBytes = streamed.read(160);
    } else if (file != null) {
      final archive = _archive = await ComicArchive.open(file);
      final metadata = book.comicPages;
      pages = [
        for (final (index, entry) in archive.entries.indexed)
          ComicPage({
            'index': index,
            if (index < metadata.length) ...metadata[index].json,
            'href': entry,
          }),
      ];
      // Use the server order when it supplies entry names for this archive.
      if (metadata.length == pages.length &&
          metadata.every((page) => page.json['href'] is String)) {
        pages = metadata;
      }
      _read = (page) => archive.read(page.href);
    } else {
      final client = api!;
      final result = await client.pages(book.id);
      pages = (result['pages'] as List)
          .cast<Json>()
          .map(ComicPage.new)
          .toList();
      _read = (page) => client.bytes(
        '${client.bookPath(book.id)}/pages/${page.index}?w=$_streamed',
      );
      _thumbBytes = (page) =>
          client.bytes('${client.bookPath(book.id)}/pages/${page.index}?w=160');
    }
    if (pages.isEmpty) throw const AppError('The comic has no readable pages.');
    webtoon = isWebtoon([
      for (final page in pages)
        Size(
          (page.json['width'] as num? ?? 0).toDouble(),
          (page.json['height'] as num? ?? 0).toDouble(),
        ),
    ]);
    _index = _indexFor(restart ? null : book.locator);
  }

  int _indexFor(Json? locator) {
    final href = locator?['href'];
    final entry = pages.indexWhere((page) => page.href == href);
    return entry >= 0
        ? entry
        : ((locatorPosition(locator) ?? 1) - 1).clamp(0, pages.length - 1);
  }

  @override
  Future<void> goTo(Json locator) => seek(_indexFor(locator) + 1);

  int get current => _index;
  @override
  int get pageCount => pages.length;

  /// The width in pixels to decode a page at: what it takes on the screen
  /// (B16.6), or twice that when it's [zoomed] into.
  int decodeWidth(int index, {bool zoomed = false}) {
    final view = _view;
    if (view == null || view.isEmpty) return _streamed;
    final aspect = aspectOf(index);
    final double width;
    if (mode == ComicLayout.scroll) {
      width = view.width * _stripShare;
    } else {
      final alone = !paired || _groupOf(index).length == 1;
      final slot = alone ? view.width : view.width / 2;
      final part = alone
          ? wideParts(pages[index].spread, paired, wide, rtl).first
          : WidePart.whole;
      final shown = switch (part) {
        WidePart.left || WidePart.right => aspect / 2,
        WidePart.rotate => 1 / aspect,
        WidePart.whole => aspect,
      };
      final fitted = fittedSize(
        fit,
        Size(slot, view.height),
        [shown],
        // Original size is the file's own.
        natural: _widest / _ratio / aspect,
      );
      width = switch (part) {
        WidePart.left || WidePart.right => fitted.width * 2,
        WidePart.rotate => fitted.height,
        WidePart.whole => fitted.width,
      };
    }
    final found = trim ? edges.value[index] : null;
    final cropped = found != null && found.trims
        ? found.crop.right - found.crop.left
        : 1.0;
    final pixels = width * _ratio / cropped * (zoomed ? 2 : 1);
    // In steps, so a pixel's difference doesn't decode a page again.
    return min(_widest, max(1, (pixels / 160).ceil()) * 160);
  }

  /// A vertical strip's share of the view's width.
  double _stripShare = 1;

  /// Takes in how much room the pages have.
  void _measured(Size view, double ratio) {
    if (view == _view && ratio == _ratio) return;
    // Turned, or in another window: the pages are decoded for the new size.
    _decoded.keys.toList().forEach(_forget);
    _view = view;
    _ratio = ratio;
  }

  ImageProvider _imageOf(int index, Uint8List bytes, {bool zoomed = false}) {
    final width = decodeWidth(index, zoomed: zoomed);
    final ImageProvider image = look.sharpness > 0
        ? SharpenedImage(bytes, width: width, level: look.sharpness)
        : ResizeImage(MemoryImage(bytes), width: width, allowUpscaling: false);
    (_decoded[index] ??= {}).add(image);
    return image;
  }

  /// Lets go of a page's decoded images.
  void _forget(int index) {
    for (final image in _decoded.remove(index) ?? const <ImageProvider>{}) {
      unawaited(image.evict());
    }
  }

  /// The pages kept decoded: those shown, two ahead and one behind; a spread
  /// is two pages (B16.6).
  (int, int) get decodedPages {
    final shown = shownPages;
    return (
      max(0, shown.first - 1 - (paired ? 2 : 1)),
      min(pageCount - 1, shown.last - 1 + 2),
    );
  }

  /// The pages whose files are kept: one more ahead, and two over the network,
  /// so the pages to come are never waited for (B8.4).
  (int, int) get filedPages {
    final (first, last) = decodedPages;
    return (first, min(pageCount - 1, last + (streaming ? 2 : 1)));
  }

  /// Lets go of the pages the reader has left behind.
  void _keepNear() {
    final (first, last) = decodedPages;
    for (final index in _decoded.keys.toList()) {
      if (index < first || index > last) _forget(index);
    }
    final (from, to) = filedPages;
    bool gone(int index) => index < from || index > to;
    _files.removeWhere((index, _) => gone(index));
    _arrived.removeWhere((index, _) => gone(index));
  }

  /// Memory is short: only the pages shown stay, and the rest is read again
  /// when it's wanted.
  @override
  void freeMemory() {
    final shown = {for (final page in shownPages) page - 1};
    for (final index in _decoded.keys.toList()) {
      if (!shown.contains(index)) _forget(index);
    }
    _files.removeWhere((index, _) => !shown.contains(index));
    _arrived.removeWhere((index, _) => !shown.contains(index));
    _thumbs.clear();
  }

  Future<ImageProvider> image(int index) async =>
      _imageOf(index, await _file(index));

  Future<Uint8List> _file(int index) => _files.putIfAbsent(index, () async {
    try {
      final bytes = await _read(pages[index]);
      if (_framed && !edges.value.containsKey(index)) {
        unawaited(_readEdges(index, bytes));
      }
      if (panelMode && !panels.value.containsKey(index)) {
        unawaited(_readPanels(index, bytes));
      }
      final listed = pages[index].json;
      if ((listed['width'] is! num || listed['height'] is! num) &&
          !_aspects.containsKey(index)) {
        unawaited(_measure(index, bytes));
      }
      // Not if the reader has gone on meanwhile.
      if (_files.containsKey(index)) _arrived[index] = bytes;
      return bytes;
    } catch (_) {
      _files.remove(index);
      rethrow;
    }
  });

  bool get _framed => trim || background == ComicBackground.edge;
  bool _closed = false;

  Future<void> _readEdges(int index, Uint8List bytes) async {
    final found = await readPageEdges(bytes);
    if (_closed || found == null || edges.value.containsKey(index)) return;
    edges.value = {...edges.value, index: found};
  }

  void setFraming({ComicBackground? background, bool? trim}) {
    final next = background ?? this.background;
    final trimming = trim ?? this.trim;
    if (next == this.background && trimming == this.trim) return;
    this.background = next;
    this.trim = trimming;
    framingChanged?.call(next, trimming);
    // The pages already read are read again for their edges.
    if (_framed) {
      for (final index in _files.keys.toList()) {
        if (!edges.value.containsKey(index)) {
          unawaited(
            _read(
              pages[index],
            ).then((bytes) => _readEdges(index, bytes), onError: (Object _) {}),
          );
        }
      }
    }
    notifyListeners();
  }

  /// The colour behind the pages, or null for the reading theme's.
  Color? backgroundColor(int index) => comicBackgroundColor(
    background,
    edge: edges.value[index]?.color,
    paper: ReaderPageTheme.paper.bg,
  );

  /// A page's small picture for the page grid (B8.3): the server's 160 px
  /// copy when streaming, else the page decoded small. The last 120 are kept.
  ImageProvider thumbnail(int index) {
    final made =
        _thumbs.remove(index) ??
        ComicThumb(this, index, () => (_thumbBytes ?? _read)(pages[index]));
    _thumbs[index] = made;
    if (_thumbs.length > 120) {
      unawaited(_thumbs.remove(_thumbs.keys.first)!.evict());
    }
    return made;
  }

  /// A page's small picture as bytes, to keep with a bookmark (B8.9): the
  /// server's 160 px copy when streaming, else the page drawn 200 px wide.
  Future<Uint8List> thumbnailBytes(int index) async {
    final small = _thumbBytes;
    if (small != null) return small(pages[index]);
    final codec = await ui.instantiateImageCodec(
      await _read(pages[index]),
      targetWidth: 200,
    );
    final frame = await codec.getNextFrame();
    codec.dispose();
    try {
      final data = await frame.image.toByteData(format: ui.ImageByteFormat.png);
      if (data == null) throw StateError('The page could not be drawn.');
      return data.buffer.asUint8List();
    } finally {
      frame.image.dispose();
    }
  }

  /// The page's image, if it has arrived.
  ImageProvider? loaded(int index, {bool zoomed = false}) =>
      switch (_arrived[index]) {
        final bytes? => _imageOf(index, bytes, zoomed: zoomed),
        null => null,
      };

  /// Makes the pages near the one shown ready, the next first.
  Future<void> prefetch(BuildContext context) async {
    final (first, last) = decodedPages;
    final (from, to) = filedPages;
    final index = _index;
    final order = [
      for (var next = index; next <= to; next++) next,
      for (var before = index - 1; before >= from; before--) before,
    ];
    await Future.wait([
      for (final page in order)
        () async {
          try {
            final bytes = await _file(page);
            // The reader may have turned on since.
            if (page < first ||
                page > last ||
                _closed ||
                !_files.containsKey(page) ||
                !context.mounted) {
              return;
            }
            await precacheImage(
              _imageOf(page, bytes),
              context,
              onError: (_, _) {},
            );
          } catch (_) {
            // Shown as a page that couldn't be loaded once it's reached.
          }
        }(),
    ]);
  }

  void updatePage(int index) {
    if (index == _index) return;
    _index = index;
    controls.value = false;
    report();
    _at.value = index;
  }

  void report() {
    _keepNear();
    final page = pages[_index];
    changed({
      'href': page.href,
      'type': _mediaType(page.href),
      'locations': {
        'position': _index + 1,
        'progression': 0.0,
        'totalProgression': (_index + 1) / pageCount,
      },
    });
  }

  void setLayout(ComicLayout value) {
    if (layout == value) return;
    layout = value;
    _viewVersion++;
    preferencesChanged(layout, direction);
    notifyListeners();
  }

  void setFit(ComicFit value) {
    if (fit == value) return;
    fit = value;
    _viewVersion++;
    fitChanged?.call(value);
    notifyListeners();
  }

  /// A page's width over its height: as listed, else as measured.
  double aspectOf(int index) {
    final page = pages[index];
    if (page.json['width'] is num && page.json['height'] is num) {
      return page.aspectRatio;
    }
    return _aspects[index] ??
        edges.value[index]?.aspectRatio ??
        page.aspectRatio;
  }

  final _aspects = <int, double>{};

  Future<void> _measure(int index, Uint8List bytes) async {
    try {
      final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
      final image = await ui.ImageDescriptor.encoded(buffer);
      if (image.height > 0) _aspects[index] = image.width / image.height;
      // A catalog doesn't say which pages are spreads (B13.4).
      if (pages[index].json['spread'] == null && image.width > image.height) {
        pages[index] = ComicPage({...pages[index].json, 'spread': true});
        _viewVersion++;
      }
      image.dispose();
      buffer.dispose();
      if (!_closed) notifyListeners();
    } catch (_) {
      // Shown at the listed shape.
    }
  }

  void setDirection(ComicDirection value) {
    if (direction == value) return;
    direction = value;
    // Panels are ordered for the direction they were found in.
    if (panels.value.isNotEmpty) {
      panels.value = {};
      if (panelMode) _readAllPanels();
    }
    _viewVersion++;
    preferencesChanged(layout, direction);
    notifyListeners();
  }

  @override
  Widget view() => ListenableBuilder(
    listenable: this,
    builder: (context, _) => LayoutBuilder(
      builder: (context, constraints) {
        final paired = comicPairs(
          mode,
          spreadWindow(MediaQuery.sizeOf(context)),
          constraints.maxWidth,
        );
        this.paired = paired;
        _measured(constraints.biggest, MediaQuery.devicePixelRatioOf(context));
        final viewport = _ComicViewport(
          key: ValueKey((
            _viewVersion,
            paired,
            mode == ComicLayout.scroll ? constraints.maxWidth : 0,
          )),
          engine: this,
          paired: paired,
        );
        final magnified = ComicMagnifier(child: viewport);
        if (background == ComicBackground.theme) return magnified;
        return ListenableBuilder(
          listenable: Listenable.merge([edges, _at]),
          child: magnified,
          builder: (context, child) => AnimatedContainer(
            duration: MediaQuery.disableAnimationsOf(context)
                ? Duration.zero
                : const Duration(milliseconds: 200),
            color: backgroundColor(_index) ?? Colors.transparent,
            child: child,
          ),
        );
      },
    ),
  );

  @override
  Future<void> seek(int page) async {
    updatePage((page - 1).clamp(0, pageCount - 1));
    _viewVersion++;
    notifyListeners();
  }

  @override
  Future<void> jump(Chapter chapter) => seek(chapter.start);

  /// The pages on the screen, which turn themselves.
  _ComicViewportState? _viewport;

  @override
  bool get turning => _viewport?._moving ?? false;

  @override
  Future<void> turn(bool forward) async => _viewport?.move(forward);

  @override
  Future<void> toChapterEdge(int position, {required bool end}) {
    final (first, last) = chapterPages(book, position, pageCount);
    return seek(end ? last : first);
  }

  @override
  Future<void> preferences(
    PaperColors colors,
    ReadingSettings settings,
    double textScale,
  ) async {}

  @override
  Future<void> close() async {
    _closed = true;
    edges.dispose();
    panels.dispose();
    _archive?.close();
    _decoded.keys.toList().forEach(_forget);
    _files.clear();
    _arrived.clear();
    _thumbs.clear();
    _at.dispose();
    dispose();
  }

  static String _mediaType(String href) =>
      switch (href.split('.').last.toLowerCase()) {
        'jpg' || 'jpeg' => 'image/jpeg',
        'gif' => 'image/gif',
        'webp' => 'image/webp',
        'avif' => 'image/avif',
        'bmp' => 'image/bmp',
        _ => 'image/png',
      };
}

class _ComicViewport extends StatefulWidget {
  const _ComicViewport({super.key, required this.engine, required this.paired});
  final ComicEngine engine;
  final bool paired;

  @override
  State<_ComicViewport> createState() => _ComicViewportState();
}

class _ComicViewportState extends State<_ComicViewport> {
  ComicEngine get engine => widget.engine;

  /// What each turn shows: pages side by side, or one page whole, as one of
  /// its halves, or turned sideways (B8.8).
  late final _spreads = [
    for (final group in comicGroups(
      [for (final page in engine.pages) page.spread],
      widget.paired,
      shifts: engine.shifts,
    ))
      if (group.length == 1)
        for (final part in wideParts(
          engine.pages[group.first].spread,
          widget.paired,
          engine.wide,
          engine.rtl,
        ))
          (pages: group, part: part)
      else
        (pages: group, part: WidePart.whole),
  ];
  late int _shown = _spreads.indexWhere(
    (spread) => spread.pages.contains(engine.current),
  );
  late final _pageController = PageController(initialPage: _shown);
  final _spreadKeys = <int, GlobalKey<_FittedSpreadState>>{};

  /// The last turn went back, so the page shown opens at its end.
  bool _cameBack = false;
  ScrollController? _scroll;
  List<double>? _offsets;

  /// The page shown is larger than the screen, or zoomed: a drag pans it.
  bool _panning = false;

  @override
  void initState() {
    super.initState();
    engine._viewport = this;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(engine.prefetch(context));
    });
  }

  @override
  void dispose() {
    // A new layout's view is already in place when this one goes.
    if (engine._viewport == this) engine._viewport = null;
    _pageController.dispose();
    _scroll?.dispose();
    super.dispose();
  }

  ScrollPosition? get _position => _pageController.hasClients
      ? _pageController.position
      : (_scroll?.hasClients ?? false)
      ? _scroll!.position
      : null;

  /// Whether the pages are sliding or scrolling now.
  bool get _moving => _position?.isScrollingNotifier.value ?? false;

  void _indexChanged(int index) {
    engine.updatePage(index);
    // A page comes in halfway through its slide, and decoding the ones after
    // it then could hold a frame up (B16.5). A strip scrolls on for longer
    // than its pages last, so it's read ahead as it moves.
    final moving = _position?.isScrollingNotifier;
    if (moving == null || !moving.value || engine.mode == ComicLayout.scroll) {
      unawaited(engine.prefetch(context));
      return;
    }
    if (_waiting) return;
    _waiting = true;
    void settled() {
      if (moving.value) return;
      moving.removeListener(settled);
      _waiting = false;
      if (mounted) unawaited(engine.prefetch(context));
    }

    moving.addListener(settled);
  }

  /// The pages ahead are read once this slide ends.
  bool _waiting = false;

  List<double> _pageOffsets(double width) {
    final offsets = <double>[0];
    for (final page in engine.pages) {
      offsets.add(offsets.last + width / page.aspectRatio);
    }
    return offsets;
  }

  int _visiblePage(List<double> offsets, double offset) {
    var first = 0;
    var last = engine.pageCount;
    while (first + 1 < last) {
      final middle = (first + last) ~/ 2;
      if (offsets[middle] > offset) {
        last = middle;
      } else {
        first = middle;
      }
    }
    return first;
  }

  void _tap(TapUpDetails details, double width) {
    final zone = tapZone(
      details.localPosition.dx,
      width,
      rtl: engine.rtl,
      zones: engine.tapZones(),
    );
    if (zone == TapZone.controls) {
      engine.controls.value = !engine.controls.value;
      return;
    }
    // As a turn in an EPUB does, a turn hides the controls.
    engine.controls.value = false;
    move(zone == TapZone.forward);
  }

  /// Scrolls the strip on by itself (B3.11). The reader's finger stops it, and
  /// it goes on from there when next asked.
  Rolling roll(double pace) {
    final scroll = _scroll;
    if (scroll == null || !scroll.hasClients) return Rolling.off;
    final position = scroll.position;
    final left = position.maxScrollExtent - position.pixels;
    if (pace == 0) {
      if (_pace != 0) scroll.jumpTo(position.pixels);
      _pace = 0;
      return Rolling.off;
    }
    if (left < 1) return Rolling.end;
    if (_moving && pace == _pace) return Rolling.on;
    _pace = pace;
    unawaited(
      scroll.animateTo(
        position.maxScrollExtent,
        duration: Duration(milliseconds: (left / pace * 1000).ceil()),
        curve: Curves.linear,
      ),
    );
    return Rolling.on;
  }

  double _pace = 0;

  /// Moves on by a page, or by what the screen holds of a larger one.
  void move(bool forward) {
    final scroll = _scroll;
    if (engine.mode == ComicLayout.scroll) {
      if (scroll == null || !scroll.hasClients) return;
      final position = scroll.position;
      // A little of the last screen stays, to read on from.
      final step = position.viewportDimension * 0.9;
      final target = (position.pixels + (forward ? step : -step)).clamp(
        position.minScrollExtent,
        position.maxScrollExtent,
      );
      if (!turnSlides(context, engine.pageTurn())) {
        scroll.jumpTo(target);
        return;
      }
      unawaited(
        scroll.animateTo(
          target,
          duration: PaperMotion.pageTurn,
          curve: Curves.easeOut,
        ),
      );
      return;
    }
    // A page larger than the screen is read through first (B8.1).
    if (_spreadKeys[_shown]?.currentState?.step(forward: forward) ?? false) {
      return;
    }
    _turn(forward);
  }

  void _turn(bool forward) {
    final move = forward ? 1 : -1;
    if (!_pageController.hasClients) return;
    final target = (_pageController.page!.round() + move).clamp(
      0,
      _spreads.length - 1,
    );
    // The reader's choice, and always under Reduce Motion: no slide.
    if (!turnSlides(context, engine.pageTurn())) {
      unawaited(
        PageFade.turn(context, engine.pageTurn(), () async {
          if (_pageController.hasClients) _pageController.jumpToPage(target);
        }),
      );
      return;
    }
    unawaited(
      _pageController.animateToPage(
        target,
        duration: PaperMotion.pageTurn,
        curve: Curves.easeOut,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (engine.mode == ComicLayout.scroll) {
      return LayoutBuilder(
        builder: (context, constraints) {
          // A webtoon's strip, or one sized by hand, takes a share of the
          // width (B8.2); the pages run on with no gaps.
          final share = engine.webtoon || engine.strip != null
              ? stripWidth(
                      engine.strip,
                      spreadWindow(MediaQuery.sizeOf(context)),
                    ) /
                    100
              : 1.0;
          final width = constraints.maxWidth * share;
          engine._stripShare = share;
          final offsets = _offsets ??= _pageOffsets(width);
          final scroll = _scroll ??=
              ScrollController(
                initialScrollOffset: offsets[engine.current],
              )..addListener(() {
                final position = _scroll!.position;
                final offset = position.pixels + position.viewportDimension / 3;
                final index = _visiblePage(offsets, offset);
                if (index != engine.current) _indexChanged(index);
              });
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => engine.controls.value = !engine.controls.value,
            child: ListView.builder(
              controller: scroll,
              itemExtentBuilder: (index, _) =>
                  offsets[index + 1] - offsets[index],
              itemCount: engine.pageCount,
              padding: EdgeInsets.symmetric(
                horizontal: (constraints.maxWidth - width) / 2,
              ),
              itemBuilder: (context, index) =>
                  ComicImage(engine: engine, index: index),
            ),
          );
        },
      );
    }
    return PageView.builder(
      controller: _pageController,
      reverse: engine.rtl,
      physics: _panning ? const NeverScrollableScrollPhysics() : null,
      itemCount: _spreads.length,
      onPageChanged: (page) {
        _cameBack = page < _shown;
        _shown = page;
        // The page now shown says whether it pans.
        final shown = _spreadKeys[page]?.currentState;
        final panning = shown?._pannable ?? false;
        if (_panning != panning) setState(() => _panning = panning);
        _indexChanged(_spreads[page].pages.first);
      },
      itemBuilder: (context, page) => _FittedSpread(
        key: _spreadKeys.putIfAbsent(page, GlobalKey.new),
        engine: engine,
        pages: displayOrder(_spreads[page].pages, engine.rtl),
        part: _spreads[page].part,
        fromEnd: page < _shown || (page == _shown && _cameBack),
        onTap: _tap,
        pannable: (value) {
          if (page == _shown && _panning != value) {
            setState(() => _panning = value);
          }
        },
        turn: _turn,
      ),
    );
  }
}

/// The pages shown together, fitted as the reader chose (B8.1) and zoomable as
/// one: a pinch covers both pages of a spread. A page larger than the screen
/// pans; a tap moves through it in reading order and turns only at its end; a
/// swipe turns only from the edge it's going past.
class _FittedSpread extends StatefulWidget {
  const _FittedSpread({
    super.key,
    required this.engine,
    required this.pages,
    this.part = WidePart.whole,
    required this.fromEnd,
    required this.onTap,
    required this.pannable,
    required this.turn,
  });
  final ComicEngine engine;
  final List<int> pages;
  final WidePart part;

  /// Shown from its last corner: reached by reading backwards.
  final bool fromEnd;
  final void Function(TapUpDetails, double) onTap;
  final ValueChanged<bool> pannable;
  final ValueChanged<bool> turn;

  @override
  State<_FittedSpread> createState() => _FittedSpreadState();
}

class _FittedSpreadState extends State<_FittedSpread>
    with SingleTickerProviderStateMixin {
  final _transform = TransformationController();
  late final _motion = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 220),
  );
  Animation<Matrix4>? _moving;
  Offset _doubleTap = Offset.zero;
  bool _pannable = false;

  /// Zoomed into, so the pages are drawn from more of their files' pixels.
  bool _zoomed = false;
  PageScroll? _scroll;
  Size? _laidOut;
  Offset? _gestureFrom;

  /// The panel shown (B8.11), or null for the whole page.
  int? _panel;
  bool _panelStarted = false;
  Size _fitted = Size.zero;

  ComicEngine get engine => widget.engine;
  bool get rtl => engine.rtl;

  @override
  void initState() {
    super.initState();
    _transform.addListener(_changed);
    _motion.addListener(() {
      if (_moving case final moving?) _transform.value = moving.value;
    });
  }

  @override
  void dispose() {
    _motion.dispose();
    _transform.dispose();
    super.dispose();
  }

  double get _scale => _transform.value.getMaxScaleOnAxis();
  Offset get _at {
    final t = _transform.value.getTranslation();
    return Offset(t.x, t.y);
  }

  PageScroll? get _scaled => switch (_scroll) {
    final s? => PageScroll(s.view, s.content, _scale),
    null => null,
  };

  void _changed() {
    final zoomed = _scale > (_zoomed ? 1.1 : 1.4);
    if (zoomed != _zoomed) {
      _zoomed = zoomed;
      if (mounted) setState(() {});
    }
    final pannable = _scaled?.overflows ?? false;
    if (pannable != _pannable) {
      _pannable = pannable;
      widget.pannable(pannable);
      if (mounted) setState(() {});
    }
  }

  Matrix4 _matrix(Offset at, double scale) => Matrix4.identity()
    ..setEntry(0, 0, scale)
    ..setEntry(1, 1, scale)
    ..setEntry(0, 3, at.dx)
    ..setEntry(1, 3, at.dy);

  void _place(Offset at, {bool animate = false}) =>
      _go(_matrix(at, _scale), animate: animate);

  void _go(Matrix4 target, {bool animate = false}) {
    if (!animate || !turnSlides(context, engine.pageTurn())) {
      _motion.stop();
      _transform.value = target;
      return;
    }
    _moving = Matrix4Tween(
      begin: _transform.value,
      end: target,
    ).animate(CurvedAnimation(parent: _motion, curve: Curves.easeOut));
    unawaited(_motion.forward(from: 0));
  }

  /// A wheel moves about a page larger than the screen, and with Ctrl zooms
  /// about the pointer. Otherwise it turns the page (PageMouse).
  void _wheel(PointerSignalEvent event) {
    final scroll = _scroll;
    if (event is! PointerScrollEvent || scroll == null) return;
    final keyboard = HardwareKeyboard.instance;
    final zoom = keyboard.isControlPressed || keyboard.isMetaPressed;
    if (!zoom && !_pannable) return;
    _motion.stop();
    final scale = zoom
        ? (_scale * exp(-event.scrollDelta.dy / 220)).clamp(1.0, 5.0)
        : _scale;
    final moved = zoom
        ? event.localPosition - (event.localPosition - _at) * (scale / _scale)
        : _at - event.scrollDelta;
    final to = PageScroll(scroll.view, scroll.content, scale);
    _transform.value = _matrix(
      Offset(moved.dx.clamp(to.minX, 0), moved.dy.clamp(to.minY, 0)),
      scale,
    );
  }

  /// This page's panels, in reading order, when it's read panel by panel.
  List<Crop> get _panels {
    if (!engine.panelMode ||
        widget.pages.length != 1 ||
        widget.part != WidePart.whole ||
        engine.mode == ComicLayout.scroll) {
      return const [];
    }
    return engine.panels.value[widget.pages.first] ?? const [];
  }

  /// The view filled with panel [n]: the panel as large as fits, centred.
  Matrix4? _panelView(int n) {
    final scroll = _scroll;
    final panels = _panels;
    if (scroll == null || n < 0 || n >= panels.length) return null;
    var panel = panels[n];
    // A trimmed page shows only its trimmed part: place the panel within it.
    final trim = engine.edges.value[widget.pages.first];
    if (engine.trim && trim != null && trim.trims) {
      final t = trim.crop;
      double x(double v) => ((v - t.left) / (t.right - t.left)).clamp(0, 1);
      double y(double v) => ((v - t.top) / (t.bottom - t.top)).clamp(0, 1);
      panel = (
        left: x(panel.left),
        top: y(panel.top),
        right: x(panel.right),
        bottom: y(panel.bottom),
      );
    }
    final view = scroll.view, content = scroll.content, page = _fitted;
    final origin = Offset(
      (content.width - page.width) / 2,
      (content.height - page.height) / 2,
    );
    final rect = Rect.fromLTRB(
      origin.dx + panel.left * page.width,
      origin.dy + panel.top * page.height,
      origin.dx + panel.right * page.width,
      origin.dy + panel.bottom * page.height,
    );
    if (rect.width <= 0 || rect.height <= 0) return null;
    final scale = min(
      view.width / rect.width,
      view.height / rect.height,
    ).clamp(1.0, 5.0);
    final at = view.center(Offset.zero) - rect.center * scale;
    final zoomed = PageScroll(view, content, scale);
    return _matrix(
      Offset(at.dx.clamp(zoomed.minX, 0), at.dy.clamp(zoomed.minY, 0)),
      scale,
    );
  }

  /// Shows the first panel, or the last when read backwards into, once the
  /// page's panels are known.
  void _startPanels() {
    if (_panelStarted || _panels.isEmpty || _scroll == null) return;
    _panelStarted = true;
    final first = widget.fromEnd ? _panels.length - 1 : 0;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final target = _panelView(first);
      if (target == null) return;
      _panel = first;
      _go(target);
      _changed();
    });
  }

  /// Moves on through the page in reading order; false at its end, where the
  /// page turns.
  bool step({required bool forward}) {
    final panels = _panels;
    if (panels.isNotEmpty) {
      final from = _panel ?? (forward ? -1 : panels.length);
      final target = _panelView(from + (forward ? 1 : -1));
      if (target == null) return false;
      _panel = from + (forward ? 1 : -1);
      _go(target, animate: true);
      return true;
    }
    final scroll = _scaled;
    if (scroll == null || !scroll.overflows) return false;
    final to = forward
        ? scroll.next(_at, rtl: rtl)
        : scroll.previous(_at, rtl: rtl);
    if (to == null) return false;
    _place(to, animate: true);
    return true;
  }

  /// The view's size changed (or it's new): show where reading begins.
  void _layout(PageScroll scroll) {
    _scroll = scroll;
    if (_laidOut == scroll.view) return;
    _laidOut = scroll.view;
    // Placed again for the new size, at the panel the page starts at.
    _panel = null;
    _panelStarted = false;
    final at = widget.fromEnd ? scroll.end(rtl: rtl) : scroll.start(rtl: rtl);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _transform.value = _matrix(at, 1);
      _changed();
    });
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([engine.edges, engine.panels]),
    builder: (context, _) => LayoutBuilder(
      builder: (context, constraints) {
        final view = constraints.biggest;
        final pages = [for (final i in widget.pages) engine.pages[i]];
        final aspects = [
          for (final i in widget.pages)
            switch (widget.part) {
              WidePart.left || WidePart.right => engine.shownAspect(i) / 2,
              WidePart.rotate => 1 / engine.shownAspect(i),
              WidePart.whole => engine.shownAspect(i),
            },
        ];
        final height = pages.first.json['height'];
        final fitted = fittedSize(
          engine.fit,
          view,
          aspects,
          natural: height is num && height > 0
              ? height / MediaQuery.devicePixelRatioOf(context)
              : null,
        );
        final content = Size(
          max(fitted.width, view.width),
          max(fitted.height, view.height),
        );
        _fitted = fitted;
        _layout(PageScroll(view, content, 1));
        _startPanels();
        final total = aspects.fold(0.0, (sum, a) => sum + a);
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp: (details) => widget.onTap(details, view.width),
          onDoubleTapDown: (details) => _doubleTap = details.localPosition,
          onDoubleTap: () {
            final scroll = _scroll!;
            if (_scale > 1.01) {
              _transform.value = _matrix(scroll.start(rtl: rtl), 1);
            } else {
              // Twice the size, about the point tapped.
              final at = _at;
              final next = Offset(
                2 * at.dx - _doubleTap.dx,
                2 * at.dy - _doubleTap.dy,
              );
              final zoomed = PageScroll(scroll.view, scroll.content, 2);
              _transform.value = _matrix(
                Offset(
                  next.dx.clamp(zoomed.minX, 0),
                  next.dy.clamp(zoomed.minY, 0),
                ),
                2,
              );
            }
          },
          child: Listener(
            onPointerSignal: _wheel,
            child: InteractiveViewer(
              // The wheel is ours (B5.4).
              scaleFactor: double.infinity,
              transformationController: _transform,
              constrained: false,
              panEnabled: _pannable,
              minScale: 1,
              maxScale: 5,
              onInteractionStart: (details) {
                _motion.stop();
                _gestureFrom = details.pointerCount == 1 ? _at : null;
              },
              onInteractionEnd: (details) {
                // A swipe past the edge the view was already at turns the page.
                final from = _gestureFrom;
                final scroll = _scaled;
                _gestureFrom = null;
                if (from == null || scroll == null || !scroll.overflows) return;
                final velocity = details.velocity.pixelsPerSecond.dx;
                if (velocity.abs() < 500) return;
                // Towards the start of the row is backwards (right in RTL).
                final backwards = rtl ? velocity < 0 : velocity > 0;
                if (backwards && scroll.atStart(from, rtl: rtl)) {
                  widget.turn(false);
                } else if (!backwards && scroll.atEnd(from, rtl: rtl)) {
                  widget.turn(true);
                }
              },
              child: SizedBox(
                width: content.width,
                height: content.height,
                child: Center(
                  child: SizedBox(
                    width: fitted.width,
                    height: fitted.height,
                    child: Row(
                      children: [
                        for (final (n, index) in widget.pages.indexed)
                          SizedBox(
                            width: fitted.width * aspects[n] / total,
                            height: fitted.height,
                            child: ComicImage(
                              engine: engine,
                              index: index,
                              part: widget.part,
                              zoomed: _zoomed,
                            ),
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
    ),
  );
}

class ComicImage extends StatefulWidget {
  const ComicImage({
    super.key,
    required this.engine,
    required this.index,
    this.thumbnail = false,
    this.part = WidePart.whole,
    this.zoomed = false,
  });
  final ComicEngine engine;
  final int index;
  final bool thumbnail;
  final WidePart part;
  final bool zoomed;

  @override
  State<ComicImage> createState() => _ComicImageState();
}

class _ComicImageState extends State<ComicImage> {
  late Future<ImageProvider> _image = _load();

  /// The page has shown, so it stays while it's decoded at another size.
  bool _drawn = false;

  Future<ImageProvider> _load() => widget.thumbnail
      ? SynchronousFuture(widget.engine.thumbnail(widget.index))
      : widget.engine.image(widget.index);

  @override
  void didUpdateWidget(ComicImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.index != oldWidget.index || widget.engine != oldWidget.engine) {
      _image = _load();
      _drawn = false;
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: _image,
    builder: (context, snapshot) {
      if (snapshot.hasError) {
        return widget.thumbnail
            ? const Icon(Icons.broken_image_outlined)
            : Center(
                child: TextButton(
                  onPressed: () {
                    setState(() {
                      _image = _load();
                    });
                  },
                  child: const Text('Could not load this page. Retry'),
                ),
              );
      }
      final image = widget.thumbnail
          ? widget.engine.thumbnail(widget.index)
          : widget.engine.loaded(widget.index, zoomed: widget.zoomed) ??
                snapshot.data;
      if (image == null) return const _PageComing();
      Widget page(BoxFit fit) => _looked(
        widget.thumbnail ? null : widget.engine.look.colorMatrix,
        Image(
          // The page stays as it is while it's decoded again, sharper.
          key: ValueKey(widget.index),
          gaplessPlayback: true,
          image: image,
          fit: fit,
          // Read but not decoded yet: said to be coming, not left blank.
          frameBuilder: widget.thumbnail
              ? null
              : (_, child, frame, now) {
                  _drawn = _drawn || now || frame != null;
                  return _drawn ? child : const _PageComing();
                },
          errorBuilder: (_, _, _) => Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Text(
                widget.engine.pages[widget.index].failure,
                textAlign: TextAlign.center,
              ),
            ),
          ),
          semanticLabel: 'Comic page ${widget.index + 1}',
        ),
      );
      final engine = widget.engine;
      if (widget.thumbnail) return page(BoxFit.contain);
      return ValueListenableBuilder(
        valueListenable: engine.edges,
        builder: (context, edges, _) {
          final found = edges[widget.index];
          // Trimmed (B8.7), then halved for a split page (B8.8); drawn at
          // the shape the page was measured at.
          final trimmed = engine.trim && found != null && found.trims
              ? found.crop
              : wholePage;
          final crop = cropPart(trimmed, widget.part);
          final Widget shown = crop == wholePage
              ? page(BoxFit.contain)
              : Center(
                  child: CroppedPage(
                    crop: crop,
                    aspectRatio:
                        found?.aspectRatio ?? engine.aspectOf(widget.index),
                    child: page(BoxFit.fill),
                  ),
                );
          return widget.part == WidePart.rotate
              ? RotatedBox(quarterTurns: 3, child: shown)
              : shown;
        },
      );
    },
  );
}

/// A page that takes a moment. One that's nearly there doesn't flash a spinner.
class _PageComing extends StatefulWidget {
  const _PageComing();

  @override
  State<_PageComing> createState() => _PageComingState();
}

class _PageComingState extends State<_PageComing> {
  bool _long = false;
  late final _timer = Timer(const Duration(milliseconds: 200), () {
    setState(() => _long = true);
  });

  @override
  void initState() {
    super.initState();
    _timer;
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _long
      ? const Center(child: CircularProgressIndicator())
      : const SizedBox.expand();
}

/// A page's small picture (B8.3). It keeps nothing but the picture itself: a
/// page's file can be megabytes, and a grid shows a hundred (B16.6).
class ComicThumb extends ImageProvider<ComicThumb> {
  const ComicThumb(this.of, this.index, this.read);
  final Object of;
  final int index;
  final Future<Uint8List> Function() read;

  @override
  Future<ComicThumb> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(ComicThumb key, ImageDecoderCallback decode) =>
      OneFrameImageStreamCompleter(_load(decode));

  Future<ImageInfo> _load(ImageDecoderCallback decode) async {
    final codec = await decode(
      await ui.ImmutableBuffer.fromUint8List(await read()),
      getTargetSize: (width, height) =>
          ui.TargetImageSize(width: min(200, width)),
    );
    try {
      return ImageInfo(image: (await codec.getNextFrame()).image);
    } finally {
      codec.dispose();
    }
  }

  @override
  bool operator ==(Object other) =>
      other is ComicThumb && identical(other.of, of) && other.index == index;

  @override
  int get hashCode => Object.hash(identityHashCode(of), index);
}

/// A page drawn through the colour changes chosen for it (B8.10).
Widget _looked(List<double>? matrix, Widget child) => matrix == null
    ? child
    : ColorFiltered(colorFilter: ColorFilter.matrix(matrix), child: child);

/// A magnifier that follows your finger (B8.10): press and hold on a page,
/// then move; it shows what's under the finger, above it, 2.5 times larger,
/// and the page keeps its fit. It goes when the finger lifts.
class ComicMagnifier extends StatefulWidget {
  const ComicMagnifier({super.key, required this.child});
  final Widget child;

  static const size = Size(180, 180);
  static const scale = 2.5;

  @override
  State<ComicMagnifier> createState() => _ComicMagnifierState();
}

class _ComicMagnifierState extends State<ComicMagnifier> {
  Offset? _at;

  @override
  Widget build(BuildContext context) {
    final at = _at;
    const size = ComicMagnifier.size;
    // Above the finger, so it doesn't cover what it shows; below it near the top.
    final lift = at == null || at.dy > size.height * 1.1
        ? -size.height * 0.75
        : size.height * 0.75;
    return GestureDetector(
      onLongPressStart: (d) => setState(() => _at = d.localPosition),
      onLongPressMoveUpdate: (d) => setState(() => _at = d.localPosition),
      onLongPressEnd: (_) => setState(() => _at = null),
      onLongPressCancel: () => setState(() => _at = null),
      child: Stack(
        fit: StackFit.passthrough,
        children: [
          widget.child,
          if (at != null)
            Positioned(
              left: at.dx - size.width / 2,
              top: at.dy - size.height / 2 + lift,
              child: Semantics(
                label: 'Magnifier',
                child: RawMagnifier(
                  key: const ValueKey('comic-magnifier'),
                  size: size,
                  magnificationScale: ComicMagnifier.scale,
                  focalPointOffset: Offset(0, -lift),
                  decoration: const MagnifierDecoration(
                    shape: CircleBorder(
                      side: BorderSide(color: Color(0x59000000), width: 2),
                    ),
                    shadows: [
                      BoxShadow(
                        color: Color(0x59000000),
                        blurRadius: 24,
                        offset: Offset(0, 6),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
