import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../theme/paper_theme.dart';

/// Every page of a comic or PDF at a glance (B8.3): a grid that builds its
/// pictures as it scrolls, opened at the page being read, with that page and
/// the bookmarked ones marked. Returns the page chosen (from 0).
Future<int?> showPageGrid(
  BuildContext context, {
  required int count,
  required int current,
  required Set<int> bookmarked,
  required Widget Function(int index) thumbnail,
  String Function(int index)? label,
}) => showDialog<int>(
  context: context,
  builder: (context) => Dialog.fullscreen(
    child: PageGrid(
      count: count,
      current: current,
      bookmarked: bookmarked,
      thumbnail: thumbnail,
      label: label ?? (index) => '${index + 1}',
    ),
  ),
);

class PageGrid extends StatelessWidget {
  const PageGrid({
    super.key,
    required this.count,
    required this.current,
    required this.bookmarked,
    required this.thumbnail,
    required this.label,
  });
  final int count;
  final int current;
  final Set<int> bookmarked;
  final Widget Function(int index) thumbnail;
  final String Function(int index) label;

  static const _tile = 112.0;
  static const _gap = 12.0;
  static const _caption = 22.0;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Pages'),
        leading: IconButton(
          icon: const Icon(Icons.close),
          tooltip: 'Close',
          onPressed: () => Navigator.of(context).pop(),
        ),
      ),
      body: LayoutBuilder(
        builder: (context, constraints) {
          final columns = max(
            2,
            (constraints.maxWidth / (_tile + _gap)).floor(),
          );
          final width = (constraints.maxWidth - (columns + 1) * _gap) / columns;
          final extent = width * 1.45 + _caption;
          // Opened with the page being read in view.
          final row = current ~/ columns;
          final offset = max(0.0, row * (extent + _gap) - extent);
          return GridView.builder(
            controller: ScrollController(initialScrollOffset: offset),
            padding: const EdgeInsets.all(_gap),
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: columns,
              mainAxisSpacing: _gap,
              crossAxisSpacing: _gap,
              mainAxisExtent: extent,
            ),
            itemCount: count,
            itemBuilder: (context, index) {
              final here = index == current;
              final marked = bookmarked.contains(index);
              return Semantics(
                button: true,
                selected: here,
                label: [
                  'Page ${label(index)}',
                  if (here) 'the page you are on',
                  if (marked) 'bookmarked',
                ].join(', '),
                excludeSemantics: true,
                onTap: () => Navigator.of(context).pop(index),
                child: InkWell(
                  key: ValueKey('page-$index'),
                  onTap: () => Navigator.of(context).pop(index),
                  borderRadius: BorderRadius.circular(6),
                  child: Column(
                    children: [
                      Expanded(
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            DecoratedBox(
                              decoration: BoxDecoration(
                                border: Border.all(
                                  color: here ? c.accent : c.line,
                                  width: here ? 3 : 1,
                                ),
                                borderRadius: BorderRadius.circular(4),
                              ),
                              child: Padding(
                                padding: const EdgeInsets.all(3),
                                child: thumbnail(index),
                              ),
                            ),
                            if (marked)
                              Positioned(
                                top: 0,
                                right: 4,
                                child: Icon(
                                  Icons.bookmark,
                                  key: ValueKey('bookmark-$index'),
                                  color: c.accent,
                                  size: 22,
                                ),
                              ),
                          ],
                        ),
                      ),
                      SizedBox(
                        height: _caption,
                        child: Center(
                          child: Text(
                            label(index),
                            style: PaperText.status.copyWith(
                              color: here ? c.accent : c.textSecondary,
                              fontWeight: here ? FontWeight.w700 : null,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }
}

/// A page's small picture once it arrives; its number until then, or if it
/// can't be had (a PDF read offline).
class PageThumbnail extends StatelessWidget {
  const PageThumbnail({super.key, required this.image, required this.number});
  final Future<ImageProvider>? image;
  final int number;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final placeholder = Center(
      child: Text(
        '$number',
        style: PaperText.status.copyWith(color: c.textTertiary),
      ),
    );
    final image = this.image;
    if (image == null) return placeholder;
    return FutureBuilder(
      future: image,
      builder: (context, snapshot) => switch (snapshot.data) {
        final ImageProvider provider => Image(
          image: provider,
          fit: BoxFit.contain,
          errorBuilder: (_, _, _) => placeholder,
        ),
        null => placeholder,
      },
    );
  }
}
