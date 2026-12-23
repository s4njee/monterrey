import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:share_plus/share_plus.dart';

import '../data/models.dart';
import '../data/notes_export.dart';
import '../data/reading_marks.dart';
import '../data/session.dart';
import '../data/sync_journal.dart';
import '../reader/reading_place.dart';
import '../theme/paper_theme.dart';
import '../ui/bookmark_picture.dart';
import '../ui/highlight_style.dart';
import '../ui/note_text.dart';
import '../ui/quote_drag.dart';
import '../ui/share_quote.dart';
import 'common.dart';
import 'highlight_editor.dart';
import 'reader_side_panel.dart';

enum ReadingMarksTab { contents, bookmarks, notes, quotes }

class ReadingMarksSheet extends StatefulWidget {
  const ReadingMarksSheet({
    super.key,
    required this.session,
    required this.book,
    required this.onOpen,
    this.current,
    this.shown,
    this.onChapter,
    this.onGoToPage,
    this.printedPage,
    this.initialTab = ReadingMarksTab.bookmarks,
    this.onClose,
  });

  final Session session;
  final Book book;
  final Json? current;

  /// The page being shown, to know which marks are on it (B4.2).
  final ShownPage? shown;
  final ValueChanged<Json> onOpen;
  final ValueChanged<Chapter>? onChapter;

  /// Asks for a page to go to, from Contents (B4.3).
  final VoidCallback? onGoToPage;

  /// The printed page of an EPUB that's being read, for "now" in Contents.
  final String? printedPage;
  final ReadingMarksTab initialTab;

  /// Shown as a panel beside the page when set (TAB-9): it fills the height,
  /// and Done calls this. Choosing a chapter or a mark leaves it open.
  final VoidCallback? onClose;

  @override
  State<ReadingMarksSheet> createState() => _ReadingMarksSheetState();
}

class _ReadingMarksSheetState extends State<ReadingMarksSheet> {
  Session get _session => widget.session;
  Book get _book => widget.book;
  late final _account = _session.account;
  late Future<List<ReadingMark>> _marks = _session.readingMarks(
    _account,
    _book.id,
  );
  bool _busy = false;
  String? _error;
  final _queries = <ReadingMarksTab, String>{};
  final _colors = <ReadingMarksTab, String>{};
  final _tags = <ReadingMarksTab, String>{};

  @override
  void initState() {
    super.initState();
    _session.readingMarksUpdates.addListener(_reload);
  }

  @override
  void dispose() {
    _session.readingMarksUpdates.removeListener(_reload);
    super.dispose();
  }

  void _reload() {
    final next = _session.readingMarks(_account, _book.id);
    setState(() {
      _marks = next;
    });
  }

  Future<void> _change(
    Future<void> Function() action, {
    String error = 'Could not save this reading mark.',
  }) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } catch (_) {
      if (mounted) setState(() => _error = error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _toggleBookmark(Json locator) => _change(() async {
    await _session.toggleBookmark(_account, _book, locator, page: widget.shown);
  });

  void _nameBookmark(ReadingMark mark) => _change(() async {
    final name = await editBookmarkName(
      context,
      location: markLocationLabel(_book, mark.locator),
      name: mark.note,
    );
    if (name == null || !mounted) return;
    await _session.nameBookmark(_account, _book.id, mark, name);
  });

  void _editPage(Json locator, [ReadingMark? mark]) => _change(() async {
    final value = await editPageNote(
      context,
      location: markLocationLabel(_book, locator),
      record: mark,
    );
    if (value == null || !mounted) return;
    if (value.note.isEmpty && mark != null) {
      await _session.deleteReadingMark(_account, _book.id, mark);
    } else {
      await _session.savePageNote(
        _account,
        _book.id,
        locator,
        value.note,
        id: mark?.id,
        tags: value.tags,
      );
    }
  });

  void _editQuote(SyncRecord record, {required bool noteOnly}) =>
      _change(() async {
        final value = await editHighlight(
          context,
          locator: record.value['locator'] as Json,
          record: record,
          noteOnly: noteOnly,
          colorNames: _session.colorNames,
        );
        if (value != null && mounted) {
          await _session.saveHighlight(
            _book,
            record.id,
            value,
            after: record.updatedAt,
            accountKey: _account,
          );
        }
      });

  void _copy(String quote) => _change(() async {
    await Clipboard.setData(ClipboardData(text: quote));
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Quote copied.')));
    }
  }, error: 'Could not copy this quote.');

  void _export(
    BuildContext button,
    List<SyncRecord> passages,
    List<ReadingMark> pageNotes,
  ) => _change(() async {
    final box = button.findRenderObject();
    await SharePlus.instance.share(
      ShareParams(
        text: notesMarkdown(
          _book,
          passages,
          pageNotes: pageNotes,
          colorNames: _session.colorNames,
        ),
        subject: '${_book.title} · Notes and quotes',
        sharePositionOrigin: box is RenderBox
            ? box.localToGlobal(Offset.zero) & box.size
            : null,
      ),
    );
  }, error: 'Could not share these notes.');

  @override
  Widget build(BuildContext context) {
    final tabs = [
      if (widget.onChapter != null && _book.contents.isNotEmpty)
        ReadingMarksTab.contents,
      ReadingMarksTab.bookmarks,
      ReadingMarksTab.notes,
      ReadingMarksTab.quotes,
    ];
    final panel = widget.onClose != null;
    final marks = DefaultTabController(
      length: tabs.length,
      initialIndex: tabs.contains(widget.initialTab)
          ? tabs.indexOf(widget.initialTab)
          : 0,
      child: ListenableBuilder(
        listenable: _session.syncUpdates,
        builder: (context, _) => FutureBuilder(
          future: _marks,
          builder: (context, snapshot) {
            final marks = snapshot.data ?? const <ReadingMark>[];
            final notes =
                marks.where((m) => m.kind == ReadingMarkKind.pageNote).toList()
                  ..sort(
                    (a, b) => (markPosition(_book, a.locator) ?? 0).compareTo(
                      markPosition(_book, b.locator) ?? 0,
                    ),
                  );
            final quotes = _session.account == _account
                ? _session.highlights(_book.id).where((item) {
                    final locator = item.value['locator'];
                    return locator is Json &&
                        highlightQuote(locator).trim().isNotEmpty;
                  }).toList()
                : const <SyncRecord>[];
            return Column(
              children: [
                Padding(
                  padding: EdgeInsets.fromLTRB(
                    panel ? 22 : 24,
                    panel ? 14 : 0,
                    panel ? 10 : 24,
                    0,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Semantics(
                          header: true,
                          child: Text(
                            'Reading marks',
                            style: PaperText.sheetTitle.copyWith(
                              color: context.colors.ink,
                            ),
                          ),
                        ),
                      ),
                      if (quotes.isNotEmpty || notes.isNotEmpty)
                        Builder(
                          builder: (button) => IconButton(
                            tooltip: 'Export notes and quotes as Markdown',
                            icon: const Icon(Icons.ios_share),
                            onPressed: _busy
                                ? null
                                : () => _export(button, quotes, notes),
                          ),
                        ),
                      if (panel) PanelDone(onClose: widget.onClose),
                    ],
                  ),
                ),
                TabBar(
                  isScrollable: true,
                  tabAlignment: TabAlignment.start,
                  tabs: [
                    for (final tab in tabs)
                      Tab(
                        text: switch (tab) {
                          ReadingMarksTab.contents => 'Contents',
                          ReadingMarksTab.bookmarks => 'Bookmarks',
                          ReadingMarksTab.notes => 'Notes',
                          ReadingMarksTab.quotes => 'Quotes',
                        },
                      ),
                  ],
                ),
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.all(12),
                    child: InlineError(message: _error!),
                  ),
                if (snapshot.hasError)
                  Padding(
                    padding: const EdgeInsets.all(12),
                    child: InlineError(
                      message: 'Could not load bookmarks and page notes.',
                      onRetry: _reload,
                    ),
                  ),
                Expanded(
                  child: TabBarView(
                    children: [
                      for (final tab in tabs)
                        switch (tab) {
                          ReadingMarksTab.contents => _list(tab, [
                            if (widget.onGoToPage case final goToPage?)
                              Align(
                                alignment: AlignmentDirectional.centerStart,
                                child: TextButton.icon(
                                  // In line with the chapters below.
                                  style: TextButton.styleFrom(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 2,
                                    ),
                                  ),
                                  onPressed: goToPage,
                                  icon: const Icon(Icons.numbers, size: 18),
                                  label: const Text('Go to page'),
                                ),
                              ),
                            ChapterRows(
                              chapters: _book.contents,
                              length: ReadingPlace(
                                _book,
                                _session.wordsPerMinute,
                              ).chapterLength,
                              position: locatorPosition(widget.current) ?? 1,
                              pageLabels: _book.pageLabels,
                              printedPage: widget.printedPage,
                              onSelected: widget.onChapter!,
                            ),
                          ]),
                          ReadingMarksTab.bookmarks => _bookmarks(
                            marks
                                .where(
                                  (m) => m.kind == ReadingMarkKind.bookmark,
                                )
                                .toList(),
                            snapshot.connectionState == ConnectionState.waiting,
                          ),
                          ReadingMarksTab.notes => _passages(
                            tab,
                            quotes,
                            notes,
                            localReady:
                                snapshot.connectionState ==
                                    ConnectionState.done &&
                                !snapshot.hasError,
                          ),
                          ReadingMarksTab.quotes => _passages(
                            tab,
                            quotes,
                            const [],
                          ),
                        },
                    ],
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
    if (panel) return ReaderSidePanel(label: 'Reading marks', child: marks);
    return SafeArea(
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * 0.77,
        child: marks,
      ),
    );
  }

  Widget _list(ReadingMarksTab tab, List<Widget> children) => ListView(
    key: PageStorageKey(tab),
    padding: EdgeInsets.fromLTRB(
      20,
      12,
      20,
      MediaQuery.viewInsetsOf(context).bottom + 24,
    ),
    children: children,
  );

  Widget _bookmarks(List<ReadingMark> marks, bool loading) {
    final current = widget.current;
    final saved =
        current != null &&
        marks.any(
          (mark) =>
              markShown(widget.shown, mark.locator) ||
              bookmarkAnchor(_book, mark.locator) ==
                  bookmarkAnchor(_book, current),
        );
    return _list(ReadingMarksTab.bookmarks, [
      if (current != null && !loading)
        OutlinedButton.icon(
          icon: Icon(
            saved
                ? Icons.bookmark_remove_outlined
                : Icons.bookmark_add_outlined,
          ),
          label: Text(saved ? 'Remove current bookmark' : 'Bookmark this page'),
          onPressed: _busy ? null : () => _toggleBookmark(current),
        ),
      if (loading)
        const Center(child: CircularProgressIndicator())
      else if (marks.isEmpty)
        const ListTile(title: Text('No bookmarks yet.')),
      for (final mark in marks)
        ListTile(
          leading: switch (locatorPosition(mark.locator)) {
            final page? when _book.comic && page > 0 => BookmarkPicture(
              session: _session,
              book: _book,
              page: page,
            ),
            _ => const Icon(Icons.bookmark_outline),
          },
          title: Text(
            mark.note.isEmpty
                ? markLocationLabel(_book, mark.locator)
                : mark.note,
          ),
          subtitle: mark.note.isEmpty
              ? null
              : Text(markLocationLabel(_book, mark.locator)),
          onTap: _busy ? null : () => widget.onOpen(mark.locator),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                tooltip: 'Name bookmark',
                icon: const Icon(Icons.edit_outlined),
                onPressed: _busy ? null : () => _nameBookmark(mark),
              ),
              IconButton(
                tooltip: 'Remove bookmark',
                icon: const Icon(Icons.delete_outline),
                onPressed: _busy
                    ? null
                    : () => _change(
                        () => _session.deleteReadingMark(
                          _account,
                          _book.id,
                          mark,
                        ),
                      ),
              ),
            ],
          ),
        ),
    ]);
  }

  Widget _passages(
    ReadingMarksTab tab,
    List<SyncRecord> quotes,
    List<ReadingMark> pageNotes, {
    bool localReady = true,
  }) {
    final noteOnly = tab == ReadingMarksTab.notes;
    final current = widget.current;
    if (noteOnly) {
      quotes = quotes
          .where((r) => (r.value['note'] as String? ?? '').trim().isNotEmpty)
          .toList();
    }
    final query = _queries[tab] ?? '';
    final q = query.trim().toLowerCase();
    final tint = _colors[tab];
    final names = colorLabels(_session.colorNames);
    final tags = tagsIn([
      for (final quote in quotes) noteTags(quote.value),
      for (final note in pageNotes) note.tags,
    ]);
    final tag = tags.contains(_tags[tab]) ? _tags[tab] : null;
    final groups = groupNotes(
      _book,
      quotes,
      query: query,
      color: tint,
      tag: tag,
    );
    final pages = tint == null
        ? pageNotes.where(
            (n) =>
                (tag == null || filterPageNotes([n], tag: tag).isNotEmpty) &&
                (q.isEmpty ||
                    n.note.toLowerCase().contains(q) ||
                    markLocationLabel(
                      _book,
                      n.locator,
                    ).toLowerCase().contains(q)),
          )
        : const <ReadingMark>[];
    final used = {
      for (final record in quotes) record.value['color'] as String? ?? 'paper',
    };
    final hasAny = quotes.isNotEmpty || pageNotes.isNotEmpty;
    return _list(tab, [
      if (noteOnly && current != null)
        OutlinedButton.icon(
          icon: const Icon(Icons.note_add_outlined),
          label: const Text('Add note to this page'),
          onPressed: _busy || !localReady ? null : () => _editPage(current),
        ),
      if (hasAny) ...[
        TextFormField(
          initialValue: query,
          decoration: InputDecoration(
            hintText: noteOnly ? 'Search notes' : 'Search quotes',
            prefixIcon: const Icon(Icons.search),
          ),
          onChanged: (value) => setState(() => _queries[tab] = value),
        ),
        if (used.length > 1 || tint != null)
          Wrap(
            spacing: 8,
            children: [
              ChoiceChip(
                label: const Text('All'),
                selected: tint == null,
                onSelected: (_) => setState(() => _colors.remove(tab)),
              ),
              for (final color in used)
                ChoiceChip(
                  label: Text(names[color] ?? color),
                  selected: tint == color,
                  onSelected: (selected) => setState(() {
                    if (selected) {
                      _colors[tab] = color;
                    } else {
                      _colors.remove(tab);
                    }
                  }),
                ),
            ],
          ),
        if (tags.isNotEmpty)
          Wrap(
            spacing: 8,
            children: [
              for (final name in tags)
                ChoiceChip(
                  label: Text('#$name'),
                  selected: tag == name,
                  onSelected: (selected) => setState(
                    () => selected ? _tags[tab] = name : _tags.remove(tab),
                  ),
                ),
            ],
          ),
      ],
      if (!hasAny)
        ListTile(
          title: Text(noteOnly ? 'No notes yet.' : 'No quotes yet.'),
          subtitle: Text(
            noteOnly && !_book.paged
                ? 'Add a page note or select text and choose Note.'
                : noteOnly
                ? 'Add a note from an open page.'
                : _book.paged
                ? 'Text quotes are available in EPUBs.'
                : 'Select text in the book and choose Quote.',
          ),
        ),
      if (hasAny && pages.isEmpty && groups.isEmpty)
        ListTile(
          title: Text(noteOnly ? 'No notes match.' : 'No quotes match.'),
        ),
      if (pages.isNotEmpty) ...[
        _section('Page notes'),
        for (final mark in pages)
          ListTile(
            leading: const Icon(Icons.sticky_note_2_outlined),
            title: NoteText(mark.note),
            subtitle: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                NoteTags(mark.tags),
                Text(markLocationLabel(_book, mark.locator)),
              ],
            ),
            onTap: _busy ? null : () => widget.onOpen(mark.locator),
            trailing: IconButton(
              tooltip: 'Edit page note',
              icon: const Icon(Icons.edit_outlined),
              onPressed: _busy ? null : () => _editPage(mark.locator, mark),
            ),
          ),
      ],
      for (final (chapter, entries) in groups) ...[
        _section(
          chapter.isEmpty ? (noteOnly ? 'Passage notes' : 'Quotes') : chapter,
        ),
        for (final entry in entries) _passage(entry, noteOnly),
      ],
    ]);
  }

  Widget _section(String title) => Padding(
    padding: const EdgeInsets.fromLTRB(12, 18, 12, 4),
    child: Text(
      title.toUpperCase(),
      style: PaperText.eyebrow.copyWith(color: context.colors.textSecondary),
    ),
  );

  Widget _passage(NoteEntry entry, bool noteOnly) => QuoteDrag(
    quote: entry.quote,
    book: _book,
    child: HighlightBar(
      color: entry.color,
      child: ListTile(
        contentPadding: const EdgeInsetsDirectional.only(start: 14),
        title: noteOnly
            ? NoteText(entry.note)
            : Text(
                entry.quote,
                maxLines: 5,
                overflow: TextOverflow.ellipsis,
                style: quoteStyle(
                  context.colors,
                  entry.color,
                  entry.underlined,
                ),
              ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (noteOnly)
              Text(
                '“${entry.quote}”',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            NoteTags(entry.tags),
            Text(markLocationLabel(_book, entry.locator)),
          ],
        ),
        onTap: _busy ? null : () => widget.onOpen(entry.locator),
        trailing: noteOnly
            ? IconButton(
                tooltip: 'Edit note',
                icon: const Icon(Icons.edit_outlined),
                onPressed: _busy
                    ? null
                    : () => _editQuote(entry.record, noteOnly: true),
              )
            : PopupMenuButton<VoidCallback>(
                tooltip: 'Quote actions',
                enabled: !_busy,
                onSelected: (act) => act(),
                itemBuilder: (_) => [
                  PopupMenuItem(
                    value: () => _copy(entry.quote),
                    child: const Text('Copy quote'),
                  ),
                  PopupMenuItem(
                    value: () => shareQuote(context, entry.quote, _book),
                    child: const Text('Share quote'),
                  ),
                  PopupMenuItem(
                    value: () => _editQuote(entry.record, noteOnly: false),
                    child: const Text('Edit quote'),
                  ),
                ],
              ),
      ),
    ),
  );
}
