// The home page's shelves (backlog B10.3): Continue reading, On deck, Recently
// added, series that grew, Want to read and pinned filters.
import 'package:material_ui/material_ui.dart';

import '../data/filters.dart';
import '../data/models.dart';
import '../data/personal.dart';
import '../data/series.dart';
import '../data/session.dart';
import 'choose_books.dart';
import 'common.dart';
import 'shelf_items.dart';

class HomeShelves extends StatelessWidget {
  const HomeShelves({
    super.key,
    required this.session,
    required this.shelves,
    required this.current,
    required this.cover,
    required this.onBook,
    required this.onSeries,
    required this.onMenu,
    required this.onAll,
    required this.onArrange,
  });

  final Session session;
  final List<HomeShelf> shelves;

  /// The book on the card above the shelves; it isn't repeated in them.
  final String? current;
  final double cover;
  final ValueChanged<Book> onBook;
  final ValueChanged<SeriesSummary> onSeries;
  final void Function(Book, Offset) onMenu;
  final ValueChanged<ShelfChoice> onAll;
  final VoidCallback onArrange;

  @override
  Widget build(BuildContext context) {
    final gutter = pageGutter(context);
    final shown = [
      for (final shelf in shelves)
        if (!shelf.hidden)
          (
            shelf,
            [
              for (final book in shelf.books)
                if (shelf.id != 'continue' || book.id != current)
                  session.withLocalState(book),
            ],
            shelf.series,
          ),
    ].where((s) => s.$2.isNotEmpty || s.$3.isNotEmpty);
    return SliverList.list(
      children: [
        for (final (shelf, books, series) in shown) ...[
          Padding(
            padding: EdgeInsets.fromLTRB(gutter, 24, gutter - 12, 6),
            child: Row(
              children: [
                Expanded(
                  child: Semantics(
                    header: true,
                    child: Text(
                      shelf.id == 'continue' && current != null
                          ? 'Also reading'
                          : shelf.name,
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ),
                ),
                if (shelf.query.isNotEmpty)
                  TextButton(
                    onPressed: () => onAll(
                      ShelfChoice.fromQuery(shelf.query, title: shelf.name),
                    ),
                    child: Semantics(
                      label: 'See all of ${shelf.name}',
                      excludeSemantics: true,
                      child: const Text('See all'),
                    ),
                  ),
              ],
            ),
          ),
          ShelfRow(
            count: series.isNotEmpty ? series.length : books.length,
            cover: cover,
            gutter: gutter,
            tile: (i) => series.isNotEmpty
                ? ShelfTile.series(
                    session,
                    series[i],
                    layout: ShelfLayout.titles,
                    onTap: (_) => onSeries(series[i]),
                  )
                : ShelfTile.book(
                    session,
                    books[i],
                    // The same book can be on two shelves.
                    key: ValueKey('${shelf.id}:${books[i].id}'),
                    layout: ShelfLayout.titles,
                    onTap: (_) => onBook(books[i]),
                    onMenu: (at) => onMenu(books[i], at),
                  ),
          ),
        ],
        if (shown.isEmpty)
          Padding(
            padding: EdgeInsets.fromLTRB(gutter, 24, gutter, 0),
            child: const Text('Books you add and read show here.'),
          ),
        Padding(
          padding: EdgeInsets.fromLTRB(gutter - 12, 16, gutter, 28),
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton(
              onPressed: onArrange,
              child: const Text('Arrange this page…'),
            ),
          ),
        ),
      ],
    );
  }
}

/// The order of the home page's shelves, and which are shown. Pops true when
/// they were saved, to the reader's account.
class ArrangeShelves extends StatefulWidget {
  const ArrangeShelves({
    super.key,
    required this.session,
    required this.shelves,
  });

  final Session session;
  final List<HomeShelf> shelves;

  @override
  State<ArrangeShelves> createState() => _ArrangeShelvesState();
}

class _ArrangeShelvesState extends State<ArrangeShelves> {
  late List<HomeShelf> _shelves = widget.shelves;
  late final _hidden = {
    for (final shelf in widget.shelves)
      if (shelf.hidden) shelf.id,
  };
  bool _busy = false;

  Future<void> _save() async {
    setState(() => _busy = true);
    try {
      await widget.session.api!.putItem('shelves', 'home', {
        'order': [for (final shelf in _shelves) shelf.id],
        'hidden': [..._hidden],
      });
      if (mounted) Navigator.pop(context, true);
    } catch (error) {
      if (!mounted) return;
      setState(() => _busy = false);
      say(context, errorMessage(error, 'Could not save the home page.'));
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Arrange the home page'),
      actions: [
        TextButton(onPressed: _busy ? null : _save, child: const Text('Save')),
        const SizedBox(width: 8),
      ],
    ),
    body: ReorderableListView(
      padding: EdgeInsets.symmetric(
        horizontal: pageGutter(context),
        vertical: 12,
      ),
      buildDefaultDragHandles: false,
      header: const Text('A saved filter gets a shelf here when you pin it.'),
      onReorderItem: (from, to) =>
          setState(() => _shelves = movedItem(_shelves, from, to)),
      children: [
        for (final (i, shelf) in _shelves.indexed)
          CheckboxListTile(
            key: ValueKey(shelf.id),
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            title: Text(shelf.name),
            value: !_hidden.contains(shelf.id),
            onChanged: (shown) => setState(
              () => shown! ? _hidden.remove(shelf.id) : _hidden.add(shelf.id),
            ),
            secondary: ReorderableDragStartListener(
              index: i,
              child: Padding(
                padding: const EdgeInsets.all(8),
                child: Icon(
                  Icons.drag_handle,
                  semanticLabel: 'Move ${shelf.name}',
                ),
              ),
            ),
          ),
      ],
    ),
  );
}
