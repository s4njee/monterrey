import 'dart:convert';

import 'package:archive/archive.dart';

import 'models.dart';
import 'reading_marks.dart';
import 'sync_journal.dart';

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
  DateTime get updated => DateTime.fromMillisecondsSinceEpoch(record.updatedAt);
}

/// Groups a book's highlights by chapter, in reading order. [query] matches the
/// quote or note (case-insensitive); [color] keeps one highlight colour.
List<(String chapter, List<NoteEntry> notes)> groupNotes(
  Book book,
  List<SyncRecord> records, {
  String query = '',
  String? color,
}) {
  final q = query.trim().toLowerCase();
  final entries = <NoteEntry>[];
  for (final r in records) {
    if (r.value['deleted'] == true) continue;
    final locations = (r.value['locator'] as Json?)?['locations'] as Json?;
    final position =
        (locations?['position'] as num?)?.toInt() ??
        (((locations?['totalProgression'] as num?) ?? 0) * book.pageCount)
            .round();
    final entry = NoteEntry(r, position);
    if (color != null && entry.color != color) continue;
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

/// Markdown for a book's notes (plan S5.3.2): chapter headings, each passage as
/// a quote, the note below it, and the colour and date.
String notesMarkdown(
  Book book,
  List<SyncRecord> records, {
  List<ReadingMark> pageNotes = const [],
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
      out.write('\n<sub>Page ${n.position} · ${n.color} · $date</sub>\n');
    }
  }
  if (pageNotes.isNotEmpty) {
    out.write('\n## Page notes\n');
    for (final note in pageNotes) {
      final date = DateTime.fromMillisecondsSinceEpoch(note.updatedAt)
          .toIso8601String()
          .substring(0, 10);
      out.write(
        '\n${note.note}\n\n<sub>${markLocationLabel(book, note.locator)} · $date</sub>\n',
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
  books,
) {
  final archive = Archive();
  final taken = <String>{};
  for (final (book, highlights, pageNotes) in books) {
    final bytes = utf8.encode(
      notesMarkdown(book, highlights, pageNotes: pageNotes),
    );
    archive.addFile(
      ArchiveFile(notesFileName(book, taken), bytes.length, bytes),
    );
  }
  return ZipEncoder().encode(archive)!;
}
