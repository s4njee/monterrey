// What can be done with several books at once (backlog B10.7): chosen on a
// shelf or a series page, or all of a list.
import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../data/models.dart';
import '../data/personal.dart';
import '../data/series.dart';
import '../data/session.dart';
import '../theme/paper_theme.dart';
import 'common.dart';

void say(BuildContext context, String message) => ScaffoldMessenger.of(context)
  ..clearSnackBars()
  ..showSnackBar(SnackBar(content: Text(message)));

/// Asks before something that can't be undone.
Future<bool> confirm(
  BuildContext context,
  String title,
  String text,
  String action,
) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(text),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(action),
          ),
        ],
      ),
    ) ??
    false;

const statusNames = {
  'finished': 'Finished',
  'reading': 'Reading',
  'want': 'Want to read',
  'stopped': 'Stopped reading',
  '': 'Not started',
};

/// Queues [books] and says how many; the queue shows how each goes.
Future<void> downloadBooks(
  BuildContext context,
  Session session,
  List<Book> books,
) async {
  final messenger = ScaffoldMessenger.of(context);
  void tell(String message) => messenger
    ..clearSnackBars()
    ..showSnackBar(SnackBar(content: Text(message)));
  if (books.length > 3) {
    tell('Adding ${bookCount(books.length)} to your downloads…');
  }
  try {
    final queued = await session.downloadAll(books);
    tell(
      queued == 0
          ? 'These books are downloaded already, or on their way.'
          : '${bookCount(queued)} added to your downloads.',
    );
  } catch (error) {
    tell(errorMessage(error, 'Could not download these books.'));
  }
}

/// Adds [books] to a collection, new or there already.
Future<bool> addToCollection(
  BuildContext context,
  Session session,
  List<Book> books,
) async {
  final chosen = await showDialog<(String, bool)>(
    context: context,
    builder: (_) => PlaceDialog(
      title: 'Add to collection',
      newLabel: 'New collection name',
      places: [
        for (final entry in session.collections().entries)
          (
            entry.key,
            entry.key,
            books.length == 1 &&
                entry.value.any((item) => item.id == books.single.id),
          ),
      ],
    ),
  );
  if (chosen == null || !context.mounted) return false;
  final (name, remove) = chosen;
  await session.setCollectionFor(books, name, remove: remove);
  if (context.mounted && books.length > 1) {
    say(context, '${bookCount(books.length)} added to $name.');
  }
  return true;
}

/// Adds [books] to one of the reader's lists, or a new one (B10.6).
Future<bool> addToList(
  BuildContext context,
  Session session,
  List<Book> books,
) async {
  final api = session.api;
  if (api == null) return false;
  final lists = (await api.lists()).where((list) => list.mine).toList();
  if (!context.mounted) return false;
  final chosen = await showDialog<(String, bool)>(
    context: context,
    builder: (_) => PlaceDialog(
      title: 'Add to reading list',
      newLabel: 'New reading list',
      maxLength: 200,
      places: [for (final list in lists) (list.id, list.name, false)],
    ),
  );
  if (chosen == null || !context.mounted) return false;
  final entries = [for (final book in books) ListEntry.of(book)];
  final list = lists.where((l) => l.id == chosen.$1).firstOrNull;
  String message;
  if (list == null) {
    await api.createList(chosen.$1, entries);
    message = '${bookCount(books.length)} added to ${chosen.$1}.';
  } else {
    final now = await api.list(list.id);
    final has = {for (final entry in now.items) entry.bookId};
    final added = [
      for (final entry in entries)
        if (!has.contains(entry.bookId)) entry,
    ];
    if (added.isNotEmpty) {
      await api.updateList(list.id, {
        'entries': [
          for (final entry in [...now.items, ...added]) entry.value,
        ],
      });
    }
    message = added.isEmpty
        ? '${list.name} already has ${books.length == 1 ? 'it' : 'them'}.'
        : '${bookCount(added.length)} added to ${list.name}.';
  }
  if (context.mounted) say(context, message);
  return true;
}

/// Picks a collection or list, or names a new one. Pops what was picked (the
/// new one's name) and whether to take the books out of it instead.
class PlaceDialog extends StatefulWidget {
  const PlaceDialog({
    super.key,
    required this.title,
    required this.newLabel,
    required this.places,
    this.maxLength = 80,
  });

  final String title;
  final String newLabel;

  /// What it's picked by, its name, and whether the book is in it already.
  final List<(String, String, bool)> places;
  final int maxLength;

  @override
  State<PlaceDialog> createState() => _PlaceDialogState();
}

class _PlaceDialogState extends State<PlaceDialog> {
  final _name = TextEditingController();

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _add() {
    final name = _name.text.trim();
    if (name.isNotEmpty) Navigator.pop(context, (name, false));
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final (id, name, member) in widget.places)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(name),
              trailing: Icon(
                member ? Icons.remove_circle_outline : Icons.add_circle_outline,
              ),
              onTap: () => Navigator.pop(context, (id, member)),
            ),
          TextField(
            controller: _name,
            maxLength: widget.maxLength,
            decoration: InputDecoration(labelText: widget.newLabel),
            onSubmitted: (_) => _add(),
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      TextButton(onPressed: _add, child: const Text('Add')),
    ],
  );
}

/// The bar at the foot of a page while books are being chosen.
class SelectionBar extends StatefulWidget {
  const SelectionBar({
    super.key,
    required this.session,
    required this.books,
    required this.shown,
    required this.onChoose,
    required this.onChanged,
    required this.onClose,
    this.collection,
  });

  final Session session;
  final List<Book> books;

  /// Every book on the shelf now, for All.
  final List<Book> shown;

  /// The collection on show, to take books out of.
  final String? collection;
  final ValueChanged<List<Book>> onChoose;

  /// The books were changed, and choosing is over.
  final VoidCallback onChanged;
  final VoidCallback onClose;

  @override
  State<SelectionBar> createState() => _SelectionBarState();
}

class _SelectionBarState extends State<SelectionBar> {
  bool _busy = false;

  Future<void> _run(Future<bool> Function() action) async {
    setState(() => _busy = true);
    try {
      if (await action()) widget.onChanged();
    } catch (error) {
      if (mounted) {
        say(context, errorMessage(error, 'Could not change these books.'));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final books = widget.books;
    final session = widget.session;
    final ready = !_busy && books.isNotEmpty;
    final all = books.length >= widget.shown.length;
    final collection = widget.collection;
    return Material(
      color: c.surface,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          child: Row(
            children: [
              IconButton(
                tooltip: 'Stop choosing',
                icon: const Icon(Icons.close),
                onPressed: widget.onClose,
              ),
              Expanded(
                child: Semantics(
                  liveRegion: true,
                  child: Text(
                    books.isEmpty
                        ? 'Choose books'
                        : '${bookCount(books.length)} chosen',
                    overflow: TextOverflow.ellipsis,
                    style: PaperText.body.copyWith(color: c.ink),
                  ),
                ),
              ),
              TextButton(
                onPressed: _busy
                    ? null
                    : () => widget.onChoose(all ? const [] : widget.shown),
                child: Text(all && books.isNotEmpty ? 'None' : 'All'),
              ),
              PopupMenuButton<String>(
                tooltip: 'Mark as',
                enabled: ready,
                icon: const Icon(Icons.done_all),
                onSelected: (status) => _run(() async {
                  await session.setStatuses(books, status);
                  if (context.mounted) {
                    say(
                      context,
                      '${bookCount(books.length)} marked as '
                      '${statusNames[status]!.toLowerCase()}.',
                    );
                  }
                  return true;
                }),
                itemBuilder: (_) => [
                  for (final entry in statusNames.entries)
                    PopupMenuItem(value: entry.key, child: Text(entry.value)),
                ],
              ),
              IconButton(
                tooltip: 'Download',
                icon: const Icon(Icons.download_outlined),
                onPressed: ready && session.mayDownload
                    ? () {
                        unawaited(downloadBooks(context, session, books));
                        widget.onClose();
                      }
                    : null,
              ),
              PopupMenuButton<String>(
                tooltip: 'Add to',
                enabled: ready,
                icon: const Icon(Icons.playlist_add),
                onSelected: (to) => _run(() async {
                  switch (to) {
                    case 'collection':
                      return addToCollection(context, session, books);
                    case 'private':
                      await session.private.mark(true, books: books);
                      return true;
                    case 'list':
                      return addToList(context, session, books);
                    default:
                      await session.setCollectionFor(
                        books,
                        collection!,
                        remove: true,
                      );
                      return true;
                  }
                }),
                itemBuilder: (_) => [
                  const PopupMenuItem(
                    value: 'collection',
                    child: Text('Add to collection'),
                  ),
                  const PopupMenuItem(
                    value: 'list',
                    child: Text('Add to reading list'),
                  ),
                  if (session.private.on)
                    const PopupMenuItem(
                      value: 'private',
                      child: Text('Make private'),
                    ),
                  if (collection != null)
                    PopupMenuItem(
                      value: 'remove',
                      child: Text('Remove from $collection'),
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
