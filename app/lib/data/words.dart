// Words you looked up (backlog B4.7), kept with their sentence and book if you
// turn it on, reviewed as flash cards and exported for Anki. They sync as
// `word` changes. The rules and their cases are shared with the web:
// design/words.json.
import 'dart:convert';

import '../reader/lookup.dart';
import 'models.dart';
import 'sync_journal.dart';

const wordBoxDays = [0, 1, 3, 7, 16, 35, 90];

class KeptWord {
  const KeptWord({
    required this.bookId,
    required this.id,
    required this.word,
    this.meaning = '',
    this.sentence = '',
    this.language = '',
    this.box = 0,
    this.due = 0,
    this.createdAt = 0,
  });

  final String bookId;
  final String id;
  final String word;
  final String meaning;
  final String sentence;
  final String language;

  /// The flash card's box, and when it's next due.
  final int box;
  final int due;
  final int createdAt;

  /// A synced word, or null for a deletion or one this build can't read.
  static KeptWord? fromSync(SyncRecord record) {
    final v = record.value;
    final word = v['word'];
    if (v['deleted'] == true || word is! String || word.isEmpty) return null;
    return KeptWord(
      bookId: record.bookId,
      id: record.id,
      word: word,
      meaning: v['meaning'] as String? ?? '',
      sentence: v['sentence'] as String? ?? '',
      language: v['language'] as String? ?? '',
      box: (v['box'] as int? ?? 0).clamp(0, wordBoxDays.length - 1),
      due: v['due'] as int? ?? 0,
      createdAt: v['createdAt'] as int? ?? record.updatedAt,
    );
  }

  Json get value => {
    'word': word,
    'meaning': meaning,
    'sentence': sentence,
    'language': language,
    'box': box,
    'due': due,
    'createdAt': createdAt,
    'deleted': false,
  };

  KeptWord copyWith({String? meaning, int? box, int? due}) => KeptWord(
    bookId: bookId,
    id: id,
    word: word,
    meaning: meaning ?? this.meaning,
    sentence: sentence,
    language: language,
    box: box ?? this.box,
    due: due ?? this.due,
    createdAt: createdAt,
  );

  /// The card after a review at [now].
  KeptWord reviewed({required bool known, required int now}) {
    final next = reviewWord(box, known: known, now: now);
    return copyWith(box: next.box, due: next.due);
  }
}

({int box, int due}) reviewWord(
  int box, {
  required bool known,
  required int now,
}) {
  if (!known) return (box: 0, due: now);
  final next = (box + 1).clamp(0, wordBoxDays.length - 1);
  return (
    box: next,
    due: now + Duration(days: wordBoxDays[next]).inMilliseconds,
  );
}

String _fnv(List<int> bytes, int hash) {
  for (final byte in bytes) {
    hash = ((hash ^ byte) * 0x01000193) & 0xffffffff;
  }
  return hash.toRadixString(16).padLeft(8, '0');
}

/// The word's id within its book: the same on every device.
String wordId(String word) {
  final bytes = utf8.encode(dictionaryKey(word));
  return _fnv(bytes, 0x811c9dc5) + _fnv(bytes, 0x9e3779b9);
}

const wordsCsvHeader =
    '#separator:Comma\n#html:false\n#columns:Word,Meaning,Sentence,Book\n';

/// One field of a CSV file.
String csvField(String text) {
  final safe = RegExp(r'^[=+\-@\t]').hasMatch(text) ? "'$text" : text;
  return RegExp('[",\r\n]').hasMatch(safe)
      ? '"${safe.replaceAll('"', '""')}"'
      : safe;
}

String wordsCsvRow(String word, String meaning, String sentence, String book) =>
    [word, meaning, sentence, book].map(csvField).join(',');

String wordsCsv(Iterable<(KeptWord, String)> words) =>
    wordsCsvHeader +
    [
      for (final (w, book) in words)
        '${wordsCsvRow(w.word, w.meaning, w.sentence, book)}\n',
    ].join();
