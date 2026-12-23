import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monterrey/data/api.dart';
import 'package:monterrey/data/models.dart';
import 'package:monterrey/reader/comic_engine.dart';
import 'package:monterrey/reader/page_grid.dart';
import 'package:monterrey/theme/paper_theme.dart';

/// Every page at a glance (B8.3).
void main() {
  testWidgets('the grid opens at the page being read, marks it and the '
      'bookmarks, builds as it scrolls, and goes to the page tapped', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(420, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    int? chosen;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildPaperTheme(PaperTheme.day),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              chosen = await showPageGrid(
                context,
                count: 200,
                current: 120,
                bookmarked: {3, 120, 124},
                thumbnail: (index) =>
                    PageThumbnail(image: null, number: index + 1),
              );
            },
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('page-120')).hitTestable(),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('bookmark-120')), findsOneWidget);
    expect(find.byKey(const ValueKey('bookmark-124')), findsOneWidget);
    // Far pages aren't built until scrolled to.
    expect(find.byKey(const ValueKey('page-3')), findsNothing);
    expect(find.byKey(const ValueKey('page-199')), findsNothing);
    expect(
      tester.getSemantics(find.byKey(const ValueKey('page-120'))),
      matchesSemantics(
        label: 'Page 121, the page you are on, bookmarked',
        isButton: true,
        isSelected: true,
        hasSelectedState: true,
        hasTapAction: true,
      ),
    );
    await tester.tap(find.byKey(const ValueKey('page-124')));
    await tester.pumpAndSettle();
    expect(chosen, 124);
  });

  testWidgets('a streamed comic asks the server for small pictures', (
    tester,
  ) async {
    final api = _FakeApi();
    final engine = ComicEngine(
      book: Book({'id': 'g', 'format': 'cbz', 'title': 'Grid'}),
      controls: ValueNotifier(false),
      changed: (_) {},
      preferencesChanged: (_, _) {},
      layout: ComicLayout.single,
      direction: ComicDirection.ltr,
      streaming: true,
    );
    await tester.runAsync(() => engine.open(api: api, restart: true));
    await tester.runAsync(() => shown(engine.thumbnail(2)));
    expect(api.asked, ['/api/books/g/pages/2?w=160']);
    // Kept: not asked for twice.
    await tester.runAsync(() => shown(engine.thumbnail(2)));
    expect(api.asked, hasLength(1));
    // And a bookmark's picture is the same small copy (B8.9).
    await tester.runAsync(() => engine.thumbnailBytes(1));
    expect(api.asked.last, '/api/books/g/pages/1?w=160');

    // A JPEG XL page the app can't draw says so (B8.14).
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: ComicImage(engine: engine, index: 3)),
      ),
    );
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump();
    }
    expect(
      find.text("This page is JPEG XL, a format the app can't show yet."),
      findsOneWidget,
    );
  });
}

/// Loads a picture as a grid that shows it would.
Future<void> shown(ImageProvider image) {
  final done = Completer<void>();
  image
      .resolve(ImageConfiguration.empty)
      .addListener(
        ImageStreamListener(
          (_, _) => done.isCompleted ? null : done.complete(),
          onError: done.completeError,
        ),
      );
  return done.future;
}

/// A PNG of one pixel.
const _dot =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';

class _FakeApi extends MonterreyApi {
  _FakeApi() : super(Uri.parse('http://127.0.0.1:9'));
  final asked = <String>[];

  @override
  Future<Json> pages(String id) async => {
    'pages': [
      for (var i = 0; i < 4; i++)
        {
          'index': i,
          'href': i == 3 ? '$i.jxl' : '$i.png',
          'width': 500,
          'height': 750,
        },
    ],
  };

  @override
  Future<Uint8List> bytes(String path) async {
    asked.add(path);
    // The JPEG XL page can't be decoded.
    return path.contains('/pages/3') ? Uint8List(0) : base64Decode(_dot);
  }
}
