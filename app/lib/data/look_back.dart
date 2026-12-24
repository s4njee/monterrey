// A daily handful of past highlights (B7.7). The rules are the web's too
// (web/src/reader/lookBack.ts); the cases are in design/notes.json.
import 'models.dart';
import 'notes_export.dart';
import 'sync_journal.dart';

/// FNV-1a, over characters that are all ASCII here.
int _hash(String text) => text.codeUnits.fold(
  0x811c9dc5,
  (hash, unit) => ((hash ^ unit) * 0x01000193) & 0xffffffff,
);

/// Five highlights made before [day] began, others each day.
List<(Book, NoteEntry)> lookBack(
  Iterable<(Book, List<SyncRecord>)> books,
  DateTime day,
) {
  final start = DateTime(day.year, day.month, day.day).millisecondsSinceEpoch;
  String two(int n) => '$n'.padLeft(2, '0');
  final name = '${day.year}-${two(day.month)}-${two(day.day)}';
  final past = [
    for (final (book, highlights) in books)
      for (final (_, notes) in groupNotes(book, highlights))
        for (final note in notes)
          if (note.quote.trim().isNotEmpty && note.record.updatedAt < start)
            (book, note, _hash('$name:${note.record.id}')),
  ];
  past.sort(
    (a, b) => a.$3 != b.$3
        ? a.$3.compareTo(b.$3)
        : a.$2.record.id.compareTo(b.$2.record.id),
  );
  return [for (final (book, note, _) in past.take(5)) (book, note)];
}
