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
