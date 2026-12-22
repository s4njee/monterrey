// Books and series on a shelf (backlog B10.1, B10.13): covers, covers with
// titles, or a compact list, the same on the library, the home page, a series
// and a person's page.
import 'dart:convert';
import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../data/models.dart';
import '../data/series.dart';
import '../data/session.dart';
import '../theme/paper_theme.dart';
import '../ui/book_cover.dart';
import '../ui/paper_widgets.dart';
import 'common.dart';

enum ShelfLayout {
  covers('Covers'),
  titles('Covers and titles'),
  list('List');

  const ShelfLayout(this.label);
  final String label;
}

/// How a library's shelf looks: its series or its books, and its layout.
/// Remembered per library on this device.
class ShelfView {
  const ShelfView({this.series, this.layout});

  final bool? series;
  final ShelfLayout? layout;

  /// Comics and Manga libraries show their series until told otherwise.
  bool showsSeries(String? kind) =>
      series ?? (kind == 'comics' || kind == 'manga');
  ShelfLayout layoutFor({required bool series}) =>
      layout ?? (series ? ShelfLayout.titles : ShelfLayout.covers);

  ShelfView copyWith({bool? series, ShelfLayout? layout}) =>
      ShelfView(series: series ?? this.series, layout: layout ?? this.layout);

  static String _key(int? library) => 'shelfView.${library ?? 'all'}';

  static Future<ShelfView> load(Session session, int? library) async {
    final saved = await session.local.setting(session.account, _key(library));
    if (saved == null) return const ShelfView();
    final json = jsonDecode(saved) as Json;
    return ShelfView(
      series: json['series'] as bool?,
      layout: ShelfLayout.values.asNameMap()[json['layout']],
    );
  }

  Future<void> save(Session session, int? library) => session.local.setSetting(
    session.account,
    _key(library),
    jsonEncode({'series': ?series, 'layout': ?layout?.name}),
  );
}

/// The shelf's grid, [width] wide: as many columns as covers of [cover] width
/// allow, each tall enough for the cover and the line of progress under it, and
/// [below] for a title.
SliverGridDelegate shelfGrid(
  double width, {
  required double cover,
  required double spacing,
  double below = 0,
}) {
  final (:columns, :height) = shelfCells(width, cover: cover, spacing: spacing);
  return SliverGridDelegateWithFixedCrossAxisCount(
    crossAxisCount: columns,
    crossAxisSpacing: spacing,
    mainAxisSpacing: 16,
    mainAxisExtent: height + below,
  );
}

({int columns, double height}) shelfCells(
  double width, {
  required double cover,
  required double spacing,
}) {
  final columns = max(1, (width / (cover + spacing)).ceil());
  final cell = max(1.0, (width - spacing * (columns - 1)) / columns);
  return (columns: columns, height: max(cell / 0.64, cell * 1.5 + 8));
}

/// Room for two lines of title and one of detail under a cover, at the
/// reader's text size.
double titleHeight(BuildContext context) {
  final scale = MediaQuery.textScalerOf(context);
  return 8 + scale.scale(14) * 1.35 * 2 + scale.scale(12) * 1.35 + 2;
}

/// A book or series on a shelf.
class ShelfTile extends StatelessWidget {
  const ShelfTile({
    super.key,
    required this.art,
    required this.title,
    required this.layout,
    required this.onTap,
    this.detail = '',
    this.progress = 0,
    this.done = false,
    this.fresh = 0,
    this.downloaded = false,
    this.marked = false,
    this.chosen,
    this.onLongPress,
    this.onMenu,
  });

  factory ShelfTile.book(
    Session session,
    Book book, {
    Key? key,
    required ShelfLayout layout,
    required void Function(BuildContext) onTap,
    String? title,
    bool marked = false,
    bool? chosen,
    VoidCallback? onLongPress,
    void Function(Offset)? onMenu,
  }) {
    final finished = book.status == 'finished';
    final date = book.year == null ? '' : '${book.year}';
    return ShelfTile(
      key: key ?? ValueKey(book.id),
      art: BookArt(book: book, session: session),
      title: title ?? book.title,
      detail: title != null
          ? (finished ? 'Read' : '')
          : [
              book.author,
              if (layout == ShelfLayout.list || book.comic) date,
            ].where((part) => part.isNotEmpty).join(' · '),
      progress: finished ? 0 : book.progress,
      done: finished,
      downloaded: session.downloaded(book),
      marked: marked,
      chosen: chosen,
      layout: layout,
      onTap: onTap,
      onLongPress: onLongPress,
      onMenu: onMenu,
    );
  }

  factory ShelfTile.series(
    Session session,
    SeriesSummary series, {
    required ShelfLayout layout,
    required void Function(BuildContext) onTap,
  }) => ShelfTile(
    key: ValueKey('series:${series.id}'),
    art: BookArt(book: series.art, session: session),
    title: series.name,
    detail: [
      series.count,
      if (layout == ShelfLayout.list && series.years.isNotEmpty) series.years,
    ].join(' · '),
    progress: series.done ? 0 : series.progress,
    done: series.done,
    fresh: series.fresh,
    layout: layout,
    onTap: onTap,
  );

  final Widget art;
  final String title;
  final String detail;
  final double progress;
  final bool done;

  /// New books in a series the reader reads (B10.14).
  final int fresh;
  final bool downloaded;

  /// The book open in the pane beside the shelf.
  final bool marked;

  /// Whether it's among the books chosen; null while none are being chosen.
  final bool? chosen;
  final ShelfLayout layout;

  /// Given the tile's own context, to keep it in view.
  final void Function(BuildContext) onTap;
  final VoidCallback? onLongPress;
  final void Function(Offset)? onMenu;

  Widget _badge(PaperColors c, IconData icon, String message) => Tooltip(
    message: message,
    child: CircleAvatar(
      radius: 11,
      backgroundColor: c.surface,
      foregroundColor: c.ink,
      child: Icon(icon, size: 14),
    ),
  );

  Widget _new(PaperColors c) => DecoratedBox(
    decoration: BoxDecoration(
      color: c.accent,
      borderRadius: BorderRadius.circular(PaperRadius.pill),
    ),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      child: Text(
        '$fresh new',
        style: PaperText.status.copyWith(color: c.onAccent),
      ),
    ),
  );

  Widget _check(PaperColors c) => Icon(
    chosen! ? Icons.check_circle : Icons.circle_outlined,
    color: chosen! ? c.accent : c.ink,
    shadows: [Shadow(color: c.bg, blurRadius: 6)],
  );

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final list = layout == ShelfLayout.list;
    final body = list ? _row(c) : _cover(c);
    return MergeSemantics(
      child: Semantics(
        selected: chosen ?? (marked ? true : null),
        button: true,
        label: list || layout == ShelfLayout.titles ? null : detail,
        child: Builder(
          builder: (tile) => InkWell(
            onTap: () => onTap(tile),
            onLongPress: onLongPress,
            // A right click, or two fingers on a trackpad.
            onSecondaryTapUp: onMenu == null
                ? null
                : (details) => onMenu!(details.globalPosition),
            child: body,
          ),
        ),
      ),
    );
  }

  Widget _cover(PaperColors c) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Stack(
        children: [
          HoverLift(child: art),
          if (downloaded)
            Positioned(
              right: 6,
              bottom: 6,
              child: _badge(c, Icons.download_done, 'Downloaded'),
            ),
          if (fresh > 0) Positioned(right: 6, top: 6, child: _new(c)),
          if (chosen != null) Positioned(left: 6, top: 6, child: _check(c)),
          if (marked || chosen == true)
            Positioned.fill(
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    border: Border.all(color: c.accent, width: 3),
                    borderRadius: PaperRadius.coverGrid,
                  ),
                ),
              ),
            ),
        ],
      ),
      const SizedBox(height: 4),
      SizedBox(
        height: 3,
        child: progress > 0
            ? PaperProgressBar(value: progress, height: 3, trackColor: c.line)
            : null,
      ),
      if (layout == ShelfLayout.titles) ...[
        const SizedBox(height: 3),
        Text(
          title,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: PaperText.body.copyWith(color: c.ink, height: 1.3),
        ),
        if (detail.isNotEmpty)
          Text(
            detail,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: PaperText.small.copyWith(
              color: c.textSecondary,
              height: 1.3,
            ),
          ),
      ],
    ],
  );

  Widget _row(PaperColors c) => DecoratedBox(
    decoration: BoxDecoration(
      color: marked || chosen == true ? c.surface : null,
      border: Border(bottom: BorderSide(color: c.line)),
    ),
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        children: [
          if (chosen != null) ...[_check(c), const SizedBox(width: 12)],
          SizedBox(width: 40, child: ExcludeSemantics(child: art)),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: PaperText.listItem.copyWith(color: c.ink),
                ),
                if (detail.isNotEmpty)
                  Text(
                    detail,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: PaperText.caption.copyWith(color: c.textSecondary),
                  ),
              ],
            ),
          ),
          if (fresh > 0) ...[const SizedBox(width: 8), _new(c)],
          if (downloaded) ...[
            const SizedBox(width: 8),
            _badge(c, Icons.download_done, 'Downloaded'),
          ],
          const SizedBox(width: 12),
          Text(
            done
                ? 'Read'
                : progress > 0
                ? '${(progress * 100).round()}%'
                : '',
            style: PaperText.status.copyWith(color: c.textSecondary),
          ),
        ],
      ),
    ),
  );
}

/// The tiles of a shelf in its layout, built as they come into view.
class SliverShelf extends StatelessWidget {
  const SliverShelf({
    super.key,
    required this.count,
    required this.layout,
    required this.cover,
    required this.spacing,
    required this.tile,
  });

  final int count;
  final ShelfLayout layout;
  final double cover;
  final double spacing;
  final Widget Function(int) tile;

  @override
  Widget build(BuildContext context) => layout == ShelfLayout.list
      ? SliverList.builder(
          itemCount: count,
          itemBuilder: (context, index) => tile(index),
        )
      : SliverLayoutBuilder(
          builder: (context, constraints) => SliverGrid.builder(
            itemCount: count,
            gridDelegate: shelfGrid(
              constraints.crossAxisExtent,
              cover: cover,
              spacing: spacing,
              below: layout == ShelfLayout.titles ? titleHeight(context) : 0,
            ),
            itemBuilder: (context, index) => tile(index),
          ),
        );
}

/// One line of tiles that scrolls sideways, as on the home page.
class ShelfRow extends StatelessWidget {
  const ShelfRow({
    super.key,
    required this.count,
    required this.cover,
    required this.gutter,
    required this.tile,
  });

  final int count;
  final double cover;

  /// The page's margin, which the row scrolls through.
  final double gutter;
  final Widget Function(int) tile;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: cover * 1.5 + 10 + titleHeight(context),
    child: ListView.separated(
      scrollDirection: Axis.horizontal,
      padding: EdgeInsets.symmetric(horizontal: gutter),
      itemCount: count,
      separatorBuilder: (_, _) => const SizedBox(width: 14),
      itemBuilder: (context, index) =>
          SizedBox(width: cover, child: tile(index)),
    ),
  );
}
