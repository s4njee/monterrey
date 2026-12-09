import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../data/api.dart';
import '../data/models.dart';
import '../data/reading_settings.dart';
import '../theme/paper_theme.dart';
import 'comic_source.dart';
import 'page_turns.dart';
import 'reader_engine.dart';
import 'spreads.dart';
import 'tap_zones.dart';

export 'spreads.dart' show ComicLayout;

enum ComicDirection {
  publication('From ComicInfo'),
  ltr('Left to right'),
  rtl('Right to left');

  const ComicDirection(this.label);
  final String label;
}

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
  });

  final Book book;
  final ValueNotifier<bool> controls;
  final ValueChanged<Json> changed;
  final void Function(ComicLayout, ComicDirection) preferencesChanged;
  final bool streaming;

  /// How a page turns on a tap (TAB-4).
  final ValueGetter<PageTurn> pageTurn;
  ComicLayout layout;
  ComicDirection direction;
  late List<ComicPage> pages;
  late ComicBytes _read;
  ComicArchive? _archive;
  int _index = 0;
  int _viewVersion = 0;
  final _images = <int, Future<ImageProvider>>{};

  /// The pages whose images have arrived, so a page shows in the frame it's
  /// built: a turn without the slide (TAB-4) doesn't flash an empty page.
  final _loaded = <int, ImageProvider>{};
  static final _memoryLimit = 1600;

  @override
  bool get tapTurns => layout != ComicLayout.scroll;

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
    required bool restart,
  }) async {
    if (file != null) {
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
        '${client.bookPath(book.id)}/pages/${page.index}?w=$_memoryLimit',
      );
    }
    if (pages.isEmpty) throw const AppError('The comic has no readable pages.');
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

  Future<ImageProvider> image(int index) =>
      _images.putIfAbsent(index, () async {
        try {
          final bytes = await _read(pages[index]);
          return _loaded[index] = ResizeImage(
            MemoryImage(bytes),
            width: _memoryLimit,
            allowUpscaling: false,
          );
        } catch (_) {
          _images.remove(index);
          rethrow;
        }
      });

  /// The page's image, if it has arrived.
  ImageProvider? loaded(int index) => _loaded[index];

  Future<void> prefetch(BuildContext context, int index) async {
    final image = await this.image(index);
    if (context.mounted) {
      await precacheImage(image, context, onError: (_, _) {});
    }
  }

  void updatePage(int index) {
    if (index == _index) return;
    _index = index;
    controls.value = false;
    report();
  }

  void report() {
    _images.removeWhere((index, _) => (index - _index).abs() > 7);
    _loaded.removeWhere((index, _) => !_images.containsKey(index));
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

  void setDirection(ComicDirection value) {
    if (direction == value) return;
    direction = value;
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
          layout,
          spreadWindow(MediaQuery.sizeOf(context)),
          constraints.maxWidth,
        );
        return _ComicViewport(
          key: ValueKey((
            _viewVersion,
            paired,
            layout == ComicLayout.scroll ? constraints.maxWidth : 0,
          )),
          engine: this,
          paired: paired,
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

  @override
  Future<void> preferences(
    PaperColors colors,
    ReadingSettings settings,
    double textScale,
  ) async {}

  @override
  Future<void> close() async {
    _archive?.close();
    _images.clear();
    _loaded.clear();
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
  late final _spreads = comicGroups([
    for (final page in engine.pages) page.spread,
  ], widget.paired);
  late final _pageController = PageController(
    initialPage: _spreads.indexWhere(
      (spread) => spread.contains(engine.current),
    ),
  );
  ScrollController? _scroll;
  List<double>? _offsets;
  bool _zoomed = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _prefetch(engine.current);
    });
  }

  @override
  void dispose() {
    _pageController.dispose();
    _scroll?.dispose();
    super.dispose();
  }

  void _prefetch(int index) {
    final forward = engine.streaming ? 4 : 2;
    for (
      var next = max(0, index - 2);
      next <= min(engine.pageCount - 1, index + forward);
      next++
    ) {
      unawaited(engine.prefetch(context, next).catchError((Object _) {}));
    }
  }

  void _indexChanged(int index) {
    engine.updatePage(index);
    _prefetch(index);
  }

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
    final zone = _zoomed
        ? TapZone.controls
        : tapZone(details.localPosition.dx, width, rtl: engine.rtl);
    if (zone == TapZone.controls) {
      engine.controls.value = !engine.controls.value;
      return;
    }
    // As a turn in an EPUB does, a turn hides the controls.
    engine.controls.value = false;
    final move = zone == TapZone.forward ? 1 : -1;
    if (!_pageController.hasClients) return;
    final target = (_pageController.page!.round() + move).clamp(
      0,
      _spreads.length - 1,
    );
    // The reader's choice, and always under Reduce Motion: no slide.
    if (!turnSlides(context, engine.pageTurn())) {
      _pageController.jumpToPage(target);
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
    if (engine.layout == ComicLayout.scroll) {
      return LayoutBuilder(
        builder: (context, constraints) {
          final offsets = _offsets ??= _pageOffsets(constraints.maxWidth);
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
              padding: EdgeInsets.zero,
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
      physics: _zoomed ? const NeverScrollableScrollPhysics() : null,
      itemCount: _spreads.length,
      onPageChanged: (page) {
        if (_zoomed) setState(() => _zoomed = false);
        _indexChanged(_spreads[page].first);
      },
      itemBuilder: (context, page) {
        final spread = displayOrder(_spreads[page], engine.rtl);
        return _ZoomedSpread(
          key: ValueKey(page),
          onTap: _tap,
          zoomChanged: (value) {
            if (_zoomed != value) setState(() => _zoomed = value);
          },
          child: Row(
            children: [
              for (final index in spread)
                Expanded(
                  child: ComicImage(engine: engine, index: index),
                ),
            ],
          ),
        );
      },
    );
  }
}

class _ZoomedSpread extends StatefulWidget {
  const _ZoomedSpread({
    super.key,
    required this.onTap,
    required this.zoomChanged,
    required this.child,
  });
  final void Function(TapUpDetails, double) onTap;
  final ValueChanged<bool> zoomChanged;
  final Widget child;

  @override
  State<_ZoomedSpread> createState() => _ZoomedSpreadState();
}

class _ZoomedSpreadState extends State<_ZoomedSpread> {
  final _transform = TransformationController();
  Offset _doubleTap = Offset.zero;
  bool _zoomed = false;

  @override
  void initState() {
    super.initState();
    _transform.addListener(() {
      final zoomed = _transform.value.getMaxScaleOnAxis() > 1.01;
      if (_zoomed != zoomed) {
        setState(() => _zoomed = zoomed);
        widget.zoomChanged(zoomed);
      }
    });
  }

  @override
  void dispose() {
    _transform.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapUp: (details) => widget.onTap(details, constraints.maxWidth),
      onDoubleTapDown: (details) => _doubleTap = details.localPosition,
      onDoubleTap: () {
        final next = Matrix4.identity();
        if (!_zoomed) {
          next
            ..setEntry(0, 0, 2)
            ..setEntry(1, 1, 2)
            ..setEntry(0, 3, -_doubleTap.dx)
            ..setEntry(1, 3, -_doubleTap.dy);
        }
        _transform.value = next;
      },
      child: InteractiveViewer(
        transformationController: _transform,
        panEnabled: _zoomed,
        maxScale: 5,
        child: SizedBox.expand(child: widget.child),
      ),
    ),
  );
}

class ComicImage extends StatefulWidget {
  const ComicImage({
    super.key,
    required this.engine,
    required this.index,
    this.thumbnail = false,
  });
  final ComicEngine engine;
  final int index;
  final bool thumbnail;

  @override
  State<ComicImage> createState() => _ComicImageState();
}

class _ComicImageState extends State<ComicImage> {
  late Future<ImageProvider> _image = widget.engine.image(widget.index);

  @override
  void didUpdateWidget(ComicImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.index != oldWidget.index || widget.engine != oldWidget.engine) {
      _image = widget.engine.image(widget.index);
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: _image,
    initialData: widget.engine.loaded(widget.index),
    builder: (context, snapshot) {
      if (snapshot.hasError) {
        return widget.thumbnail
            ? const Icon(Icons.broken_image_outlined)
            : Center(
                child: TextButton(
                  onPressed: () {
                    setState(() {
                      _image = widget.engine.image(widget.index);
                    });
                  },
                  child: const Text('Could not load this page. Retry'),
                ),
              );
      }
      final image = snapshot.data;
      if (image == null) {
        return const Center(child: CircularProgressIndicator());
      }
      return Image(
        image: image,
        fit: BoxFit.contain,
        errorBuilder: (_, _, _) =>
            const Center(child: Text('This page could not be decoded.')),
        semanticLabel: 'Comic page ${widget.index + 1}',
      );
    },
  );
}
