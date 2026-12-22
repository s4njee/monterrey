import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monterrey/data/local_library.dart';
import 'package:monterrey/data/session.dart';
import 'package:monterrey/data/sync_journal.dart';
import 'package:monterrey/data/words.dart';

/// The cases are shared with the web (web/src/words.test.ts).
void main() {
  final spec = jsonDecode(
    File('../design/words.json').readAsStringSync(),
  ) as Map<String, dynamic>;
  List<Map<String, dynamic>> cases(String name) =>
      (spec[name] as List).cast<Map<String, dynamic>>();

  test('boxes', () => expect(wordBoxDays, spec['days']));
  for (final c in cases('review')) {
    test('review: ${c['name']}', () {
      final after = reviewWord(
        c['box'] as int,
        known: c['known'] as bool,
        now: c['now'] as int,
      );
      expect({'box': after.box, 'due': after.due}, c['after']);
    });
  }
  test('ids', () {
    for (final c in cases('id')) {
      expect(wordId(c['word'] as String), c['id'], reason: '${c['word']}');
    }
  });
  test('CSV', () {
    expect(wordsCsvHeader, spec['csvHeader']);
    for (final c in cases('csv')) {
      expect(
        wordsCsvRow(
          c['word'] as String,
          c['meaning'] as String,
          c['sentence'] as String,
          c['book'] as String,
        ),
        c['row'],
        reason: '${c['name']}',
      );
    }
  });

  test('a word is kept once for its book, reviewed and forgotten', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final local = LocalLibrary(Directory.systemTemp, NativeDatabase.memory());
    final session = Session(local);
    addTearDown(session.dispose);

    expect(session.keepWords, isFalse);
    await session.keepWord('b1', 'lamp', sentence: 'The lamp burned.');
    var word = session.words().single;
    expect((word.box, word.meaning), (0, ''));
    expect(word.due, word.createdAt);

    // Looked up again once a dictionary has it: the meaning is added, and a
    // card being learnt isn't started again.
    await session.saveWord(word.reviewed(known: true, now: word.due));
    await session.keepWord('b1', 'Lamp', meaning: 'a light', sentence: 'x');
    word = session.words().single;
    expect((word.word, word.box), ('lamp', 1));
    expect((word.meaning, word.sentence), ('a light', 'The lamp burned.'));
    await session.keepWord('b1', 'lamp', meaning: 'other');
    expect(session.words().single.meaning, 'a light');

    // The same word in another book has its own sentence.
    await session.keepWord('b2', 'lamp');
    expect(session.words(), hasLength(2));
    await session.forgetWord(word);
    expect(session.words().single.bookId, 'b2');

    final pending = await session.journal.pending(session.account);
    expect(pending.map((r) => r.kind).toSet(), {SyncKind.word});
  });
}
