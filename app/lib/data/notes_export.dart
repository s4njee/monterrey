import 'dart:convert';

import 'package:archive/archive.dart';

import 'models.dart';
import 'reading_marks.dart';
import 'sync_journal.dart';
import 'words.dart';

/// The tags of a highlight's or a mark's [value] (B7.3).
List<String> noteTags(Json value) => [
  if (value['deleted'] != true)
    for (final tag in value['tags'] as List? ?? const [])
      if (tag is String) tag,
];

bool _hasTag(List<String> tags, String? tag) =>
    tag == null || tags.any((t) => t.toLowerCase() == tag.toLowerCase());

/// Tags as they're typed, "nature, to read": 20 at most, each once whatever its
/// case.
List<String> typedTags(String text) {
  final tags = <String>[];
  for (final part in text.split(',')) {
    final tag = String.fromCharCodes(
      part
          .trim()
          .replaceFirst(RegExp('^#+'), '')
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim()
          .runes
          .take(40),
    ).trim();
    if (tag.isNotEmpty && tags.length < 20 && !_hasTag(tags, tag)) {
      tags.add(tag);
    }
  }
  return tags;
}

/// Every tag in use, spelled as it's first met, in order.
List<String> tagsIn(Iterable<List<String>> notes) {
  final tags = <String, String>{};
  for (final tag in notes.expand((tags) => tags)) {
    tags.putIfAbsent(tag.toLowerCase(), () => tag);
  }
  return [for (final key in tags.keys.toList()..sort()) tags[key]!];
}

/// After a note's date in an export, as Obsidian and others read them.
String _hashtags(List<String> tags) => tags.isEmpty
    ? ''
    : ' · ${tags.map((t) => '#${t.replaceAll(RegExp(r'\s+'), '-')}').join(' ')}';

/// A note or highlight with what the notes list and export need.
class NoteEntry {
  NoteEntry(this.record, this.position);

  final SyncRecord record;

  /// Reading position, for ordering and the chapter heading.
  final int position;

  Json get locator => record.value['locator'] as Json? ?? {};
  String get quote => highlightQuote(locator);
  String get note => (record.value['note'] as String? ?? '').trim();
  String get color => record.value['color'] as String? ?? 'paper';
  bool get underlined => record.value['style'] == 'underline';
  List<String> get tags => noteTags(record.value);
  DateTime get updated => DateTime.fromMillisecondsSinceEpoch(record.updatedAt);
}

/// The page a highlight is on: its own, or else the start of its file, for one
/// saved without a place in the book.
int _pageOf(Book book, Json? locator) {
  final locations = locator?['locations'] as Json?;
  if (locations?['position'] case final num position) return position.toInt();
  if (locations?['totalProgression'] case final num through) {
    return (through * book.pageCount).round();
  }
  String file(String href) => href.split('#').first;
  final href = file(locator?['href'] as String? ?? '');
  if (href.isEmpty) return 0;
  return book.contents
          .where((c) => c.pages > 0 && file(c.href) == href)
          .firstOrNull
          ?.start ??
      0;
}

/// Groups a book's highlights by chapter, in reading order. [query] matches the
/// quote or note (case-insensitive); [color] keeps one highlight colour, and
/// [tag] those with a tag.
List<(String chapter, List<NoteEntry> notes)> groupNotes(
  Book book,
  List<SyncRecord> records, {
  String query = '',
  String? color,
  String? tag,
}) {
  final q = query.trim().toLowerCase();
  final entries = <NoteEntry>[];
  for (final r in records) {
    if (r.value['deleted'] == true) continue;
    final entry = NoteEntry(r, _pageOf(book, r.value['locator'] as Json?));
    if (color != null && entry.color != color || !_hasTag(entry.tags, tag)) {
      continue;
    }
    if (q.isNotEmpty &&
        !entry.quote.toLowerCase().contains(q) &&
        !entry.note.toLowerCase().contains(q)) {
      continue;
    }
    entries.add(entry);
  }
  entries.sort((a, b) => a.position.compareTo(b.position));
  final groups = <(String, List<NoteEntry>)>[];
  for (final e in entries) {
    final chapter = book.chapterAt(e.position)?.title ?? '';
    if (groups.isEmpty || groups.last.$1 != chapter) groups.add((chapter, []));
    groups.last.$2.add(e);
  }
  return groups;
}

/// The page notes to list under a filter: a colour leaves them out, as they have
/// none. The Notes page's rules are the web's too (web/src/reader/notes.ts); the
/// cases are in design/notes.json.
List<ReadingMark> filterPageNotes(
  List<ReadingMark> pageNotes, {
  String query = '',
  String? color,
  String? tag,
}) {
  final q = query.trim().toLowerCase();
  if (color != null) return const [];
  return [
    for (final note in pageNotes)
      if (note.note.toLowerCase().contains(q) && _hasTag(note.tags, tag)) note,
  ];
}

/// Markdown for a book's notes (plan S5.3.2): chapter headings, each passage as
/// a quote, the note below it, and the colour, date and tags. [colorNames] are
/// the reader's own.
String notesMarkdown(
  Book book,
  List<SyncRecord> records, {
  List<ReadingMark> pageNotes = const [],
  Map<String, String> colorNames = const {},
}) {
  final out = StringBuffer('# ${book.title}\n');
  if (book.author.isNotEmpty) out.write('\n*${book.author}*\n');
  final groups = groupNotes(book, records);
  if (groups.isEmpty && pageNotes.isEmpty) {
    out.write('\nNo notes or highlights yet.\n');
  }
  for (final (chapter, notes) in groups) {
    out.write('\n## ${chapter.isEmpty ? 'Notes' : chapter}\n');
    for (final n in notes) {
      out.write('\n');
      for (final line in n.quote.trim().split('\n')) {
        out.write('> $line\n');
      }
      if (n.note.isNotEmpty) out.write('\n${n.note}\n');
      final date = n.updated.toIso8601String().substring(0, 10);
      final color = colorNames[n.color] ?? n.color;
      out.write(
        '\n<sub>Page ${n.position} · $color · $date${_hashtags(n.tags)}</sub>\n',
      );
    }
  }
  if (pageNotes.isNotEmpty) {
    out.write('\n## Page notes\n');
    for (final note in pageNotes) {
      final date = DateTime.fromMillisecondsSinceEpoch(note.updatedAt)
          .toIso8601String()
          .substring(0, 10);
      out.write(
        '\n${note.note}\n\n<sub>${markLocationLabel(book, note.locator)} · $date${_hashtags(note.tags)}</sub>\n',
      );
    }
  }
  return out.toString();
}

/// A file name for a book's notes: its title and author, without characters
/// that Files, Windows or Obsidian refuse.
String notesFileName(Book book, Set<String> taken) {
  final base = [book.title, if (book.author.isNotEmpty) book.author]
      .join(' - ')
      .replaceAll(RegExp(r'[\\/:*?"<>|#^\[\]\x00-\x1f]'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  final short = base.isEmpty
      ? 'Notes'
      : base.length > 120
      ? base.substring(0, 120).trim()
      : base;
  var name = '$short.md';
  for (var n = 2; taken.contains(name.toLowerCase()); n++) {
    name = '$short ($n).md';
  }
  taken.add(name.toLowerCase());
  return name;
}

/// Every book's notes as Markdown files in one zip (PR-12), one file per book.
List<int> allNotesZip(
  List<(Book book, List<SyncRecord> highlights, List<ReadingMark> pageNotes)>
  books, {
  Map<String, String> colorNames = const {},
}) {
  final archive = Archive();
  final taken = <String>{};
  for (final (book, highlights, pageNotes) in books) {
    final bytes = utf8.encode(
      notesMarkdown(
        book,
        highlights,
        pageNotes: pageNotes,
        colorNames: colorNames,
      ),
    );
    archive.addFile(
      ArchiveFile(notesFileName(book, taken), bytes.length, bytes),
    );
  }
  return ZipEncoder().encode(archive)!;
}

/// Every highlight as a CSV file for Readwise's import (B7.4), which reads tags
/// from the start of a note. A page note has no words of the book, so it goes
/// in as a highlight of its own.
String readwiseCsv(
  List<(Book book, List<SyncRecord> highlights, List<ReadingMark> pageNotes)>
  books,
) {
  final out = StringBuffer('Highlight,Title,Author,URL,Note,Location,Date\n');
  void row(
    Book book,
    String quote,
    String note,
    List<String> tags,
    int page,
    int at,
  ) {
    final date = DateTime.fromMillisecondsSinceEpoch(
      at,
      isUtc: true,
    ).toIso8601String().substring(0, 19).replaceFirst('T', ' ');
    final marked = tags
        .map((t) => '.${t.replaceAll(RegExp(r'\s+'), '-')}')
        .join(' ');
    out.writeln(
      [
        quote,
        book.title,
        book.author,
        '',
        [marked, note].where((part) => part.isNotEmpty).join('\n'),
        page > 0 ? '$page' : '',
        date,
      ].map(csvField).join(','),
    );
  }

  for (final (book, highlights, pageNotes) in books) {
    for (final (_, notes) in groupNotes(book, highlights)) {
      for (final n in notes) {
        row(
          book,
          n.quote.trim(),
          n.note,
          n.tags,
          n.position,
          n.record.updatedAt,
        );
      }
    }
    for (final n in pageNotes) {
      final page = locatorPosition(n.locator) ?? 0;
      row(book, n.note, '', n.tags, page, n.updatedAt);
    }
  }
  return out.toString();
}
