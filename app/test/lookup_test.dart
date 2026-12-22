import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:monterrey/reader/lookup.dart';

/// The cases are shared with the web reader (web/src/reader/lookup.test.ts).
void main() {
  final spec = jsonDecode(
    File('../design/lookup.json').readAsStringSync(),
  ) as Map<String, dynamic>;
  List<Map<String, dynamic>> cases(String name) =>
      (spec[name] as List).cast<Map<String, dynamic>>();

  group('lookupTerm', () {
    test('uses the spec’s limits', () {
      expect(lookupMaxWords, spec['maxWords']);
      expect(lookupMaxLength, spec['maxLength']);
    });
    for (final c in cases('lookupTerm')) {
      test(c['name'], () => expect(lookupTerm(c['text'] as String), c['term']));
    }
  });

  group('dictionaryForms', () {
    for (final c in cases('dictionaryForms')) {
      test(
        '${c['name'] ?? c['term']}',
        () => expect(dictionaryForms(c['term'] as String), c['forms']),
      );
    }
  });

  group('sentenceAround', () {
    test('uses the spec’s limit', () {
      expect(sentenceMaxLength, spec['sentenceMax']);
    });
    for (final c in cases('sentence')) {
      test(
        c['name'],
        () => expect(
          sentenceAround(
            c['before'] as String,
            c['word'] as String,
            c['after'] as String,
          ),
          c['sentence'],
        ),
      );
    }
  });

  group('translate', () {
    test('uses the spec’s limit', () {
      expect(translateMaxLength, spec['translateMax']);
    });
    for (final c in cases('translateUrl')) {
      test(
        '${c['name']}',
        () => expect(
          TranslateService.byName(c['service'] as String)
              ?.page(c['text'] as String, c['to'] as String?),
          c['url'],
        ),
      );
    }
  });

  group('wiktionaryUrl', () {
    for (final c in cases('wiktionaryUrl')) {
      test(
        c['name'],
        () => expect(
          wiktionaryUrl(c['term'] as String, c['language'] as String?),
          c['url'],
        ),
      );
    }
  });
}
