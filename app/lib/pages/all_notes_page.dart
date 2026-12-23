import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../data/models.dart';
import '../data/notes_export.dart';
import '../data/reading_marks.dart';
import '../data/session.dart';
import '../data/sync_journal.dart';
import '../theme/paper_theme.dart';
import '../ui/highlight_style.dart';
import '../ui/quote_drag.dart';
import 'comic_bookmarks_page.dart';
import 'reader_page.dart';
import 'words_page.dart';

/// Highlights and notes from every book on one page, with search, a filter by
/// book, and an export of all of them as Markdown files in a zip (PR-12).
class AllNotesPage extends StatefulWidget {
  const AllNotesPage({super.key, required this.session});
  final Session session;

  @override
  State<AllNotesPage> createState() => _AllNotesPageState();
}

/// One book's notes, with the book's details when they could be found.
class _BookNotes {
  _BookNotes(this.id, this.book, this.highlights, this.pageNotes);
  final String id;
  final Book? book;
  final List<SyncRecord> highlights;
  final List<ReadingMark> pageNotes;

  String get title => book?.title ?? 'A book no longer in the library';
  int get count =>
      highlights.where((r) => r.value['deleted'] != true).length +
      pageNotes.length;
}

class _AllNotesPageState extends State<AllNotesPage> {
  Session get session => widget.session;

  /// Null until read. A change from sync takes their place without a spinner.
  List<_BookNotes>? _notes;
  int _asked = 0;
  final _search = TextEditingController();
  String _query = '';
  String? _bookId;
  bool _exporting = false;

  /// Shows the notes at once with the books known here, then asks the server
  /// about the others (B16.10).
  Future<void> _load() async {
    final asked = ++_asked;
    final all = await session.allNotes();
    final books = await session.keptBooks(all.keys);
    void show() {
      if (!mounted || asked != _asked) return;
      setState(() {
        _notes =
            [
              for (final MapEntry(key: id, value: (highlights, pageNotes))
                  in all.entries)
                // One in a private library may be known only now.
                if (books[id] case final book
                    when book == null || !session.private.hides(book))
                  _BookNotes(
                    id,
                    book,
                    highlights,
                    [...pageNotes]
                      ..sort((a, b) => a.createdAt.compareTo(b.createdAt)),
                  ),
            ].where((b) => b.count > 0).toList()..sort(
              (a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()),
            );
      });
    }

    final missing = [
      for (final id in all.keys)
        if (!books.containsKey(id)) id,
    ];
    if (books.isNotEmpty || missing.isEmpty) show();
    if (missing.isEmpty) return;
    books.addAll(await session.askBooks(missing));
    show();
  }

  @override
  void initState() {
    super.initState();
    _reload();
    session.syncUpdates.addListener(_reload);
  }

  @override
  void dispose() {
    session.syncUpdates.removeListener(_reload);
    _search.dispose();
    super.dispose();
  }

  void _reload() {
    if (mounted) unawaited(_load().catchError((Object _) {}));
  }

  Future<void> _open(Book book, Json locator) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) =>
            ReaderPage(session: session, book: book, startAt: locator),
      ),
    );
    _reload();
  }

  Future<void> _export(BuildContext button, List<_BookNotes> notes) async {
    setState(() => _exporting = true);
    try {
      final books = [
        for (final n in notes)
          if (n.book case final book?) (book, n.highlights, n.pageNotes),
      ];
      final day = DateTime.now().toIso8601String().substring(0, 10);
      final dir = await getTemporaryDirectory();
      final file = File('${dir.path}/Monterrey notes $day.zip');
      await file.writeAsBytes(allNotesZip(books), flush: true);
      if (!mounted || !button.mounted) return;
      final box = button.findRenderObject();
      await SharePlus.instance.share(
        ShareParams(
          files: [XFile(file.path, mimeType: 'application/zip')],
          subject: 'Monterrey notes $day',
          sharePositionOrigin: box is RenderBox
              ? box.localToGlobal(Offset.zero) & box.size
              : null,
        ),
      );
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not export the notes.')),
        );
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Scaffold(
      body: SafeArea(
        child: Builder(
          builder: (context) {
            final notes = _notes;
            return CustomScrollView(
              slivers: [
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 24, 0),
                  sliver: SliverList.list(
                    children: [
                      Row(
                        children: [
                          IconButton(
                            icon: const Icon(Icons.arrow_back),
                            tooltip: 'Back',
                            onPressed: () => Navigator.pop(context),
                          ),
                          const SizedBox(width: 4),
                          Expanded(
                            child: Text(
                              'Notes',
                              style: Theme.of(context).textTheme.displayLarge,
                            ),
                          ),
                          IconButton(
                            icon: const Icon(Icons.style_outlined),
                            tooltip: 'Words you looked up',
                            onPressed: () => Navigator.of(context).push(
                              MaterialPageRoute<void>(
                                builder: (_) => WordsPage(session: session),
                              ),
                            ),
                          ),
                          IconButton(
                            icon: const Icon(
                              Icons.collections_bookmark_outlined,
                            ),
                            tooltip: 'Comic bookmarks',
                            onPressed: () => Navigator.of(context).push(
                              MaterialPageRoute<void>(
                                builder: (_) =>
                                    ComicBookmarksPage(session: session),
                              ),
                            ),
                          ),
                          if (notes != null && notes.isNotEmpty)
                            Builder(
                              builder: (button) => FilledButton.tonalIcon(
                                icon: const Icon(Icons.ios_share),
                                label: const Text('Export all'),
                                onPressed: _exporting
                                    ? null
                                    : () => unawaited(_export(button, notes)),
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 16),
                      if (notes != null && notes.isNotEmpty) ...[
                        TextField(
                          controller: _search,
                          decoration: const InputDecoration(
                            hintText: 'Search quotes and notes',
                            prefixIcon: Icon(Icons.search),
                          ),
                          onChanged: (value) => setState(() => _query = value),
                        ),
                        const SizedBox(height: 12),
                        SizedBox(
                          height: 40,
                          child: ListView(
                            scrollDirection: Axis.horizontal,
                            children: [
                              _chip('All books', null),
                              for (final n in notes)
                                _chip('${n.title} · ${n.count}', n.id),
                            ],
                          ),
                        ),
                        const SizedBox(height: 8),
                      ],
                    ],
                  ),
                ),
                if (notes == null)
                  const SliverFillRemaining(
                    child: Center(child: CircularProgressIndicator()),
                  )
                else if (notes.isEmpty)
                  SliverFillRemaining(
                    child: Center(
                      child: Text(
                        'Highlights and notes from every book show here.',
                        style: PaperText.meta.copyWith(color: c.textSecondary),
                      ),
                    ),
                  )
                else
                  ..._books(notes),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _chip(String label, String? id) => Padding(
    padding: const EdgeInsetsDirectional.only(end: 8),
    child: ChoiceChip(
      label: Text(label, overflow: TextOverflow.ellipsis),
      selected: _bookId == id,
      onSelected: (_) => setState(() => _bookId = id),
    ),
  );

  List<Widget> _books(List<_BookNotes> notes) {
    final c = context.colors;
    final q = _query.trim().toLowerCase();
    final slivers = <Widget>[];
    for (final n in notes) {
      if (_bookId != null && n.id != _bookId) continue;
      final book = n.book;
      final groups = book == null
          ? const <(String, List<NoteEntry>)>[]
          : groupNotes(book, n.highlights, query: q);
      final pageNotes = n.pageNotes
          .where((p) => q.isEmpty || p.note.toLowerCase().contains(q))
          .toList();
      if (groups.isEmpty && pageNotes.isEmpty) continue;
      final entries = [for (final (_, entries) in groups) ...entries];
      slivers.add(
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(24, 20, 24, 4),
          sliver: SliverToBoxAdapter(
            child: Semantics(
              header: true,
              child: Text(
                [
                  n.title,
                  if (book?.author.isNotEmpty == true) book!.author,
                ].join(' · '),
                style: PaperText.sectionTitle.copyWith(color: c.ink),
              ),
            ),
          ),
        ),
      );
      slivers.add(
        SliverList.builder(
          itemCount: entries.length + pageNotes.length,
          itemBuilder: (context, index) => index < entries.length
              ? _quote(book!, entries[index])
              : _pageNote(book, pageNotes[index - entries.length]),
        ),
      );
    }
    if (slivers.isEmpty) {
      slivers.add(
        SliverFillRemaining(
          hasScrollBody: false,
          child: Center(
            child: Text(
              'No notes match.',
              style: PaperText.meta.copyWith(color: c.textSecondary),
            ),
          ),
        ),
      );
    }
    slivers.add(const SliverToBoxAdapter(child: SizedBox(height: 32)));
    return slivers;
  }

  Widget _quote(Book book, NoteEntry entry) {
    final c = context.colors;
    return QuoteDrag(
      quote: entry.quote,
      book: book,
      child: ListTile(
        leading: CircleAvatar(
          backgroundColor: highlightTint(c, entry.color),
          foregroundColor: c.ink,
          child: const Icon(Icons.format_quote),
        ),
        title: Text(
          '“${entry.quote}”',
          maxLines: 5,
          overflow: TextOverflow.ellipsis,
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (entry.note.isNotEmpty)
              Text(entry.note, style: PaperText.body.copyWith(color: c.ink)),
            Text(markLocationLabel(book, entry.locator)),
          ],
        ),
        onTap: () => unawaited(_open(book, entry.locator)),
      ),
    );
  }

  Widget _pageNote(Book? book, ReadingMark note) {
    final c = context.colors;
    return ListTile(
      leading: CircleAvatar(
        backgroundColor: c.surface,
        foregroundColor: c.ink,
        child: const Icon(Icons.sticky_note_2_outlined),
      ),
      title: Text(note.note, maxLines: 5),
      subtitle: Text(
        book == null ? 'Page note' : markLocationLabel(book, note.locator),
      ),
      onTap: book == null ? null : () => unawaited(_open(book, note.locator)),
    );
  }
}
