// Reading lists (backlog B10.6): books and issues from any series, in an order
// of the reader's own, or an admin's shared with everyone.
import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../data/api.dart';
import '../data/keep_ready.dart';
import '../data/models.dart';
import '../data/personal.dart';
import '../data/session.dart';
import '../theme/paper_theme.dart';
import '../ui/paper_widgets.dart';
import 'book_page.dart';
import 'choose_books.dart';
import 'common.dart';
import 'download_widgets.dart';
import 'reader_page.dart';

/// The order a list's books are read in, for what comes after one (B10.2).
String listOrder(String id) => Uri(queryParameters: {'list': id}).query;

class ListsPage extends StatefulWidget {
  const ListsPage({super.key, required this.session});
  final Session session;

  @override
  State<ListsPage> createState() => _ListsPageState();
}

class _ListsPageState extends State<ListsPage> {
  List<ReadingList>? _lists;
  String? _error;
  bool _busy = false;

  Session get session => widget.session;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final lists = await session.api!.lists();
      if (mounted) {
        setState(() {
          _lists = lists;
          _error = null;
        });
      }
    } catch (error) {
      if (mounted) {
        setState(
          () => _error = errorMessage(error, 'Could not load your lists.'),
        );
      }
    }
  }

  Future<void> _open(String id) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ListPage(session: session, id: id),
      ),
    );
    if (mounted) await _load();
  }

  Future<void> _make(Future<ReadingList?> Function() make) async {
    setState(() => _busy = true);
    try {
      final list = await make();
      if (list != null && mounted) await _open(list.id);
    } catch (error) {
      if (mounted) {
        say(context, errorMessage(error, 'Could not make this list.'));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final lists = _lists;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Reading lists'),
        actions: [
          IconButton(
            tooltip: 'New list',
            icon: const Icon(Icons.add),
            onPressed: _busy
                ? null
                : () => _make(() async {
                    final name = await askText(
                      context,
                      'New reading list',
                      'Name',
                    );
                    if (name == null) return null;
                    return session.api!.createList(name, const []);
                  }),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          padding: EdgeInsets.symmetric(
            horizontal: pageGutter(context),
            vertical: 12,
          ),
          children: [
            if (_error != null)
              InlineError(message: _error!, onRetry: _load)
            else if (lists == null)
              const LinearProgressIndicator()
            else if (lists.isEmpty)
              const Text(
                'A reading list puts books and issues from any series in the '
                'order you choose. You can import a CBL file in the browser.',
              ),
            for (final list in lists ?? const <ReadingList>[])
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: SizedBox(
                  width: 36,
                  child: ExcludeSemantics(
                    child: BookArt(book: list.art, session: session),
                  ),
                ),
                title: Text(list.name),
                subtitle: Text(list.summary),
                onTap: () => _open(list.id),
              ),
          ],
        ),
      ),
    );
  }
}

/// Asks for one line of text; null when it's left empty or cancelled.
Future<String?> askText(
  BuildContext context,
  String title,
  String label, {
  String initial = '',
  int maxLength = 200,
}) async {
  final text = await showDialog<String>(
    context: context,
    builder: (_) => _TextDialog(title, label, initial, maxLength),
  );
  return text == null || text.trim().isEmpty ? null : text.trim();
}

class _TextDialog extends StatefulWidget {
  const _TextDialog(this.title, this.label, this.initial, this.maxLength);
  final String title;
  final String label;
  final String initial;
  final int maxLength;

  @override
  State<_TextDialog> createState() => _TextDialogState();
}

class _TextDialogState extends State<_TextDialog> {
  late final _text = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: Text(widget.title),
    content: SizedBox(
      width: 400,
      child: TextField(
        controller: _text,
        autofocus: true,
        maxLength: widget.maxLength,
        decoration: InputDecoration(labelText: widget.label),
        onSubmitted: (value) => Navigator.pop(context, value),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      TextButton(
        onPressed: () => Navigator.pop(context, _text.text),
        child: const Text('Save'),
      ),
    ],
  );
}

class ListPage extends StatefulWidget {
  const ListPage({super.key, required this.session, required this.id});
  final Session session;
  final String id;

  @override
  State<ListPage> createState() => _ListPageState();
}

class _ListPageState extends State<ListPage> {
  ReadingList? _list;
  List<ListEntry> _items = const [];
  String? _error;
  bool _editing = false;
  bool _busy = false;

  Session get session => widget.session;

  @override
  void initState() {
    super.initState();
    session.downloads.completed.addListener(_changed);
    session.syncUpdates.addListener(_changed);
    unawaited(_load());
  }

  @override
  void dispose() {
    session.downloads.completed.removeListener(_changed);
    session.syncUpdates.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  void _show(ReadingList list) => setState(() {
    _list = list;
    _items = list.items;
    _error = null;
  });

  Future<void> _load() async {
    try {
      final list = await session.readingList(widget.id);
      if (mounted) _show(list);
    } catch (error) {
      if (mounted) {
        setState(
          () => _error = errorMessage(error, 'Could not load this list.'),
        );
      }
    }
  }

  Future<void> _save(Json change) async {
    setState(() => _busy = true);
    try {
      final list = await session.api!.updateList(widget.id, change);
      await session.keepList(list);
      if (mounted) _show(list);
    } catch (error) {
      if (mounted) {
        say(context, errorMessage(error, 'Could not change this list.'));
        _show(_list!); // as the server has it
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _put(List<ListEntry> items) {
    setState(() => _items = items);
    return _save({
      'entries': [for (final entry in items) entry.value],
    });
  }

  Future<void> _open(Widget page) async {
    await Navigator.of(context)
        .push(MaterialPageRoute<void>(builder: (_) => page));
    if (mounted) await _load();
  }

  Future<void> _menu(String action, ReadingList list) async {
    switch (action) {
      case 'edit':
        setState(() => _editing = !_editing);
      case 'rename':
        final name = await askText(
          context,
          'Rename list',
          'Name',
          initial: list.name,
        );
        if (name != null) await _save({'name': name});
      case 'delete':
        if (!await confirm(
          context,
          'Delete “${list.name}”?',
          'Its books stay in the library.',
          'Delete',
        )) {
          return;
        }
        try {
          await session.api!.deleteList(list.id);
          if (mounted) Navigator.pop(context);
        } catch (error) {
          if (mounted) {
            say(context, errorMessage(error, 'Could not delete this list.'));
          }
        }
    }
  }

  /// The next entry that isn't read, by what's read on this device.
  Book? get _next {
    for (final entry in _items) {
      final book = entry.book;
      if (book == null) continue;
      final now = session.withLocalState(book);
      if (now.status != 'finished' && now.status != 'stopped') return now;
    }
    return null;
  }

  Future<void> _fix(int index) async {
    final book = await showModalBottomSheet<Book>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) =>
          FindBookSheet(api: session.api!, find: _items[index].series),
    );
    if (book == null || !mounted) return;
    await _put([
      for (final (i, entry) in _items.indexed)
        i == index ? entry.fixed(book) : entry,
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final list = _list;
    final c = context.colors;
    final gutter = pageGutter(context);
    final books = [for (final entry in _items) ?entry.book];
    final missing = _items.length - books.length;
    final read = books
        .where((b) => session.withLocalState(b).status == 'finished')
        .length;
    final next = _next;
    return Scaffold(
      appBar: AppBar(
        title: FittedHeading(list?.name ?? 'Reading list'),
        actions: [
          if (_editing)
            TextButton(
              onPressed: () => setState(() => _editing = false),
              child: const Text('Done'),
            )
          else if (list != null && list.mine)
            PopupMenuButton<String>(
              tooltip: 'List actions',
              enabled: !_busy,
              onSelected: (action) => _menu(action, list),
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'edit', child: Text('Change the order…')),
                PopupMenuItem(value: 'rename', child: Text('Rename…')),
                PopupMenuItem(value: 'delete', child: Text('Delete…')),
              ],
            ),
        ],
      ),
      body: _error != null
          ? Padding(
              padding: EdgeInsets.all(gutter),
              child: InlineError(message: _error!, onRetry: _load),
            )
          : list == null
          ? const Center(child: CircularProgressIndicator())
          : ReorderableListView.builder(
              padding: EdgeInsets.fromLTRB(gutter, 12, gutter, 28),
              buildDefaultDragHandles: false,
              header: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (list.description.isNotEmpty) ...[
                    Text(
                      list.description,
                      style: Theme.of(context).textTheme.bodyLarge,
                    ),
                    const SizedBox(height: 12),
                  ],
                  Text(
                    ReadingList({...list.json, 'finished': read}).summary,
                    style: PaperText.meta.copyWith(color: c.textSecondary),
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 10,
                    runSpacing: 8,
                    children: [
                      if (next != null)
                        PillButton.primary(
                          label:
                              '${read > 0 || next.progress > 0 ? 'Continue' : 'Start'} · ${next.title}',
                          onPressed: () => _open(
                            ReaderPage(
                              session: session,
                              book: next,
                              order: listOrder(list.id),
                              streamComic:
                                  next.comic && !session.downloaded(next),
                            ),
                          ),
                        ),
                      if (session.mayDownload &&
                          books.any((book) => !session.downloaded(book)))
                        PillButton.secondary(
                          label: 'Download all',
                          onPressed: () =>
                              unawaited(downloadBooks(context, session, books)),
                        ),
                      if (session.authenticated && books.isNotEmpty)
                        KeepReadyChip(
                          session: session,
                          source: ReadySource(
                            ReadyKind.list,
                            list.id,
                            list.name,
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  if (missing > 0)
                    Text(
                      '${missing == 1 ? 'One entry isn’t' : '$missing entries aren’t'} in the library.'
                      '${list.mine ? ' Tap one to choose its book. Each is looked for again after every scan.' : ''}',
                      style: PaperText.caption.copyWith(color: c.textSecondary),
                    ),
                  if (_items.isEmpty)
                    const Text(
                      'It’s empty. Add books from their pages, or choose '
                      'several on a shelf.',
                    ),
                ],
              ),
              itemCount: _items.length,
              onReorderItem: (from, to) => _put(movedItem(_items, from, to)),
              itemBuilder: (context, index) => _entry(list, index),
            ),
    );
  }

  Widget _entry(ReadingList list, int index) {
    final entry = _items[index];
    final summary = entry.book;
    final book = summary == null ? null : session.withLocalState(summary);
    final c = context.colors;
    final name = book?.title ?? entry.name;
    return ListTile(
      key: ValueKey('$index:${entry.bookId}:${entry.name}'),
      contentPadding: EdgeInsets.zero,
      leading: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 34,
            child: Text(
              '${index + 1}',
              style: PaperText.caption.copyWith(color: c.textTertiary),
            ),
          ),
          SizedBox(
            width: 34,
            child: book == null
                ? null
                : ExcludeSemantics(
                    child: BookArt(book: book, session: session),
                  ),
          ),
        ],
      ),
      title: Text(
        name,
        style: book == null ? TextStyle(color: c.textSecondary) : null,
      ),
      subtitle: Text(
        book == null
            ? 'Not in the library'
            : [
                if (book.status == 'finished')
                  'Read'
                else if (book.progress > 0)
                  '${(book.progress * 100).round()}%'
                else if (book.series.isNotEmpty)
                  book.series,
                if (session.downloaded(book)) 'Downloaded',
              ].join(' · '),
      ),
      onTap: _busy || _editing
          ? null
          : book != null
          ? () => _open(
              BookPage(
                session: session,
                summary: book,
                order: listOrder(list.id),
              ),
            )
          : list.mine
          ? () => _fix(index)
          : null,
      trailing: !_editing
          ? null
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  tooltip: 'Remove $name',
                  icon: const Icon(Icons.remove_circle_outline),
                  onPressed: _busy
                      ? null
                      : () => _put([..._items]..removeAt(index)),
                ),
                ReorderableDragStartListener(
                  index: index,
                  child: const Padding(
                    padding: EdgeInsets.all(8),
                    child: Icon(Icons.drag_handle, semanticLabel: 'Move'),
                  ),
                ),
              ],
            ),
    );
  }
}

/// Finds the book a missing entry stands for.
class FindBookSheet extends StatefulWidget {
  const FindBookSheet({super.key, required this.api, required this.find});
  final MonterreyApi api;
  final String find;

  @override
  State<FindBookSheet> createState() => _FindBookSheetState();
}

class _FindBookSheetState extends State<FindBookSheet> {
  late final _query = TextEditingController(text: widget.find);
  Timer? _wait;
  List<Book>? _found;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_search());
  }

  @override
  void dispose() {
    _wait?.cancel();
    _query.dispose();
    super.dispose();
  }

  Future<void> _search() async {
    final query = _query.text.trim();
    if (query.isEmpty) return;
    try {
      final page = await widget.api.books(query: query, sort: 'title');
      if (!mounted || query != _query.text.trim()) return;
      setState(() {
        _error = null;
        _found = [
          for (final json in (page['items'] as List? ?? []).cast<Json>())
            Book(json),
        ];
      });
    } catch (error) {
      if (mounted) {
        setState(() => _error = errorMessage(error, 'Could not search.'));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final found = _found;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * 0.6,
        child: ListView(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          children: [
            TextField(
              controller: _query,
              autofocus: true,
              decoration: const InputDecoration(
                labelText: 'Find it in your library',
                prefixIcon: Icon(Icons.search),
              ),
              onChanged: (_) {
                _wait?.cancel();
                _wait = Timer(const Duration(milliseconds: 250), _search);
              },
            ),
            if (_error != null) InlineError(message: _error!, onRetry: _search),
            if (found != null && found.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 16),
                child: Text(
                  'Nothing matches. Try part of the title or series.',
                ),
              ),
            for (final book in found ?? const <Book>[])
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(book.title),
                subtitle: Text(
                  [
                    book.series,
                    if (book.year != null) '${book.year}',
                  ].where((part) => part.isNotEmpty).join(' · '),
                ),
                onTap: () => Navigator.pop(context, book),
              ),
          ],
        ),
      ),
    );
  }
}
