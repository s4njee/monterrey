import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../data/api.dart';
import '../data/models.dart';
import '../data/notes_export.dart';
import '../data/reading_marks.dart';
import '../data/session.dart';
import '../data/sync_journal.dart';
import '../theme/paper_theme.dart';
import '../ui/highlight_style.dart';
import '../ui/note_text.dart';
import '../ui/quote_drag.dart';
import '../ui/share_quote.dart';
import 'comic_bookmarks_page.dart';
import 'reader_page.dart';
import 'words_page.dart';

/// Highlights and notes from every book on one page, with search, filters by book
/// and colour, and an export of all of them as Markdown files in a zip (PR-12).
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
  String? _color;
  String? _tag;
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
    unawaited(
      session.refreshColorNames().then((_) {
        if (mounted) setState(() {});
      }),
    );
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

  Future<void> _nameColors() async {
    final names = await showDialog<Map<String, String>>(
      context: context,
      builder: (_) => _ColorNames(session.colorNames),
    );
    if (names == null || !mounted) return;
    try {
      await session.nameColors(names);
      if (mounted) setState(() {});
    } on AppError catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(error.message)));
      }
    }
  }

  Future<void> _export(
    BuildContext button,
    List<_BookNotes> notes, {
    required bool readwise,
  }) async {
    setState(() => _exporting = true);
    try {
      final books = [
        for (final n in notes)
          if (n.book case final book?) (book, n.highlights, n.pageNotes),
      ];
      final day = DateTime.now().toIso8601String().substring(0, 10);
      final dir = await getTemporaryDirectory();
      final name = readwise ? 'Cafe highlights $day' : 'Cafe notes $day';
      final file = File('${dir.path}/$name.${readwise ? 'csv' : 'zip'}');
      await file.writeAsBytes(
        readwise
            ? utf8.encode(readwiseCsv(books))
            : allNotesZip(books, colorNames: session.colorNames),
        flush: true,
      );
      if (!mounted || !button.mounted) return;
      final box = button.findRenderObject();
      await SharePlus.instance.share(
        ShareParams(
          files: [
            XFile(
              file.path,
              mimeType: readwise ? 'text/csv' : 'application/zip',
            ),
          ],
          subject: name,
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

  void _words() => unawaited(
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => WordsPage(session: session)),
    ),
  );

  void _bookmarks() => unawaited(
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ComicBookmarksPage(session: session),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    // A phone's title needs the room: the other pages are in the menu there.
    final phone = MediaQuery.sizeOf(context).width < 600;
    return Scaffold(
      body: SafeArea(
        child: Builder(
          builder: (context) {
            final notes = _notes;
            final names = colorLabels(session.colorNames);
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
                            child: FittedBox(
                              alignment: AlignmentDirectional.centerStart,
                              fit: BoxFit.scaleDown,
                              child: Text(
                                'Notes',
                                style: Theme.of(context).textTheme.displayLarge,
                              ),
                            ),
                          ),
                          if (!phone) ...[
                            IconButton(
                              icon: const Icon(Icons.style_outlined),
                              tooltip: 'Words you looked up',
                              onPressed: _words,
                            ),
                            IconButton(
                              icon: const Icon(
                                Icons.collections_bookmark_outlined,
                              ),
                              tooltip: 'Comic bookmarks',
                              onPressed: _bookmarks,
                            ),
                          ],
                          if (notes != null && notes.isNotEmpty)
                            Builder(
                              builder: (button) => OutlinedButton(
                                onPressed: _exporting
                                    ? null
                                    : () => unawaited(
                                        _export(button, notes, readwise: false),
                                      ),
                                child: const Text('Export all'),
                              ),
                            ),
                          if (phone || (notes != null && notes.isNotEmpty))
                            Builder(
                              builder: (button) => PopupMenuButton<void>(
                                tooltip: phone ? 'More' : 'More exports',
                                enabled: !_exporting,
                                itemBuilder: (_) => [
                                  if (phone) ...[
                                    PopupMenuItem(
                                      onTap: _words,
                                      child: const Text('Words you looked up'),
                                    ),
                                    PopupMenuItem(
                                      onTap: _bookmarks,
                                      child: const Text('Comic bookmarks'),
                                    ),
                                  ],
                                  if (notes != null && notes.isNotEmpty)
                                    PopupMenuItem(
                                      onTap: () => unawaited(
                                        _export(button, notes, readwise: true),
                                      ),
                                      child: const Text('Export for Readwise'),
                                    ),
                                ],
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
                            hintMaxLines: 2,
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
                              _bookChip('All books', null),
                              for (final n in notes)
                                _bookChip('${n.title} · ${n.count}', n.id),
                            ],
                          ),
                        ),
                        if (_colorsIn(notes) case final colors
                            when colors.isNotEmpty) ...[
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              if (colors.length > 1 || _color != null) ...[
                                _colorChip('Any colour', null),
                                for (final color in colors)
                                  _colorChip(names[color]!, color),
                              ],
                              ActionChip(
                                label: const Text('Name colours'),
                                onPressed: _nameColors,
                              ),
                            ],
                          ),
                        ],
                        if (_tagsIn(notes) case final tags
                            when tags.isNotEmpty) ...[
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              for (final tag in tags)
                                ChoiceChip(
                                  label: Text('#$tag'),
                                  selected: _tag == tag,
                                  onSelected: (selected) => setState(
                                    () => _tag = selected ? tag : null,
                                  ),
                                ),
                            ],
                          ),
                        ],
                        const SizedBox(height: 8),
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text(
                            'Show a few past highlights in the library each day',
                            style: PaperText.body.copyWith(
                              color: c.textSecondary,
                            ),
                          ),
                          value: session.looksBack,
                          onChanged: (on) {
                            unawaited(session.setLooksBack(on));
                            setState(() {});
                          },
                        ),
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
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Center(
                        child: Text(
                          'Highlights and notes from every book show here.',
                          textAlign: TextAlign.center,
                          style: PaperText.meta.copyWith(
                            color: c.textSecondary,
                          ),
                        ),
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

  /// The colours used in the listed books, and the chosen one.
  List<String> _colorsIn(List<_BookNotes> notes) {
    final used = {
      ?_color,
      for (final n in notes)
        if (_bookId == null || n.id == _bookId)
          for (final r in n.highlights)
            if (r.value['deleted'] != true)
              r.value['color'] as String? ?? 'paper',
    };
    return highlightColors.keys.where(used.contains).toList();
  }

  /// The tags used in the listed books, and the chosen one.
  List<String> _tagsIn(List<_BookNotes> notes) => tagsIn([
    [?_tag],
    for (final n in notes)
      if (_bookId == null || n.id == _bookId) ...[
        for (final r in n.highlights) noteTags(r.value),
        for (final note in n.pageNotes) note.tags,
      ],
  ]);

  Widget _bookChip(String label, String? id) => Padding(
    padding: const EdgeInsetsDirectional.only(end: 8),
    child: ChoiceChip(
      label: Text(label, overflow: TextOverflow.ellipsis),
      selected: _bookId == id,
      onSelected: (_) => setState(() => _bookId = id),
    ),
  );

  Widget _colorChip(String label, String? color) => ChoiceChip(
    avatar: color == null
        ? null
        : CircleAvatar(backgroundColor: highlightTint(context.colors, color)),
    label: Text(label),
    selected: _color == color,
    onSelected: (_) => setState(() => _color = color),
  );

  Widget _section(String title) => title.isEmpty
      ? const SizedBox.shrink()
      : Padding(
          padding: const EdgeInsets.fromLTRB(24, 14, 24, 4),
          child: Text(
            title.toUpperCase(),
            style: PaperText.eyebrow.copyWith(
              color: context.colors.textTertiary,
            ),
          ),
        );

  List<Widget> _books(List<_BookNotes> notes) {
    final c = context.colors;
    final slivers = <Widget>[];
    for (final n in notes) {
      if (_bookId != null && n.id != _bookId) continue;
      final book = n.book;
      final groups = book == null
          ? const <(String, List<NoteEntry>)>[]
          : groupNotes(
              book,
              n.highlights,
              query: _query,
              color: _color,
              tag: _tag,
            );
      final pageNotes = filterPageNotes(
        n.pageNotes,
        query: _query,
        color: _color,
        tag: _tag,
      );
      if (groups.isEmpty && pageNotes.isEmpty) continue;
      // Built as they scroll into view.
      final rows = <Widget Function()>[
        for (final (chapter, entries) in groups) ...[
          () => _section(chapter),
          for (final entry in entries) () => _quote(book!, entry),
        ],
        if (pageNotes.isNotEmpty) () => _section('Page notes'),
        for (final note in pageNotes) () => _pageNote(book, note),
      ];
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
          itemCount: rows.length,
          itemBuilder: (context, index) => rows[index](),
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
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: HighlightBar(
          color: entry.color,
          child: ListTile(
            contentPadding: const EdgeInsetsDirectional.only(start: 14),
            title: Text(
              entry.quote,
              maxLines: 5,
              overflow: TextOverflow.ellipsis,
              style: quoteStyle(c, entry.color, entry.underlined),
            ),
            subtitle: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (entry.note.isNotEmpty)
                  NoteText(
                    entry.note,
                    style: PaperText.body.copyWith(color: c.ink),
                  ),
                NoteTags(entry.tags),
                Text(markLocationLabel(book, entry.locator)),
              ],
            ),
            trailing: entry.quote.isEmpty
                ? null
                : IconButton(
                    tooltip: 'Share quote',
                    icon: const Icon(Icons.ios_share),
                    onPressed: () =>
                        unawaited(shareQuote(context, entry.quote, book)),
                  ),
            onTap: () => unawaited(_open(book, entry.locator)),
          ),
        ),
      ),
    );
  }

  Widget _pageNote(Book? book, ReadingMark note) => ListTile(
    contentPadding: const EdgeInsets.symmetric(horizontal: 24),
    title: NoteText(note.note),
    subtitle: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        NoteTags(note.tags),
        Text(
          book == null ? 'Page note' : markLocationLabel(book, note.locator),
        ),
      ],
    ),
    onTap: book == null ? null : () => unawaited(_open(book, note.locator)),
  );
}

/// Says what each colour is for (B7.3). One left empty keeps its own name.
class _ColorNames extends StatefulWidget {
  const _ColorNames(this.given);
  final Map<String, String> given;

  @override
  State<_ColorNames> createState() => _ColorNamesState();
}

class _ColorNamesState extends State<_ColorNames> {
  late final _names = {
    for (final color in highlightColors.keys)
      color: TextEditingController(text: widget.given[color]),
  };

  @override
  void dispose() {
    for (final name in _names.values) {
      name.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Name colours'),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final MapEntry(key: color, value: own)
              in highlightColors.entries)
            TextField(
              controller: _names[color],
              maxLength: 40,
              decoration: InputDecoration(
                labelText: own,
                counterText: '',
                prefixIcon: Icon(
                  Icons.circle,
                  color: highlightTint(context.colors, color),
                ),
              ),
            ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, {
          for (final MapEntry(key: color, value: field) in _names.entries)
            if (field.text.trim() case final name
                when name.isNotEmpty && name != highlightColors[color])
              color: name,
        }),
        child: const Text('Save names'),
      ),
    ],
  );
}
