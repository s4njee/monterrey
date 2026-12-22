import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:monterrey/reader/print_page_list.dart';

/// Printed pages of an EPUB on the screen (B4.3). What printed-page.js
/// reports is tested in web/src/reader/appPrintedPage.test.ts.
void main() {
  final list = PrintPageList(
    [
      ('OEBPS/preface.xhtml#pxi', 'xi'),
      ('OEBPS/one.xhtml#p1', '1'),
      ('OEBPS/one.xhtml#p2', ' 2 '),
      ('OEBPS/one.xhtml#p3', '3'),
      ('OEBPS/two.xhtml#p4', '4'),
      ('OEBPS/plate%201.xhtml', '5'),
    ],
    [
      'OEBPS/cover.xhtml',
      'OEBPS/preface.xhtml',
      'OEBPS/one.xhtml',
      'OEBPS/notes.xhtml',
      'OEBPS/two.xhtml',
      'OEBPS/plate%201.xhtml',
    ],
  );
  String report({
    List<String> on = const [],
    int clear = 0,
    List<String> before = const [],
    bool more = false,
  }) =>
      'cafe:${jsonEncode({'on': on, 'clear': clear, 'before': before, 'more': more})}';
  String? at(String file, [String? report]) =>
      list.onScreen('OEBPS/$file.xhtml', report);

  test('numbers are as printed', () {
    expect(list.labels, ['xi', '1', '2', '3', '4', '5']);
    expect(list.isEmpty, isFalse);
  });

  test('no page starts on the screen: the one before it runs on', () {
    expect(at('one', report(before: ['fig2', 'p2', 'p1'])), '2');
    expect(at('one', report(on: ['fig3'], before: ['p2', 'p1'])), '2');
  });

  test('pages that start on the screen are shown with the one before', () {
    expect(at('one', report(on: ['p2'], before: ['p1'])), '1–2');
    expect(at('one', report(on: ['x', 'p2', 'p3'], before: ['p1'])), '1–3');
  });

  test('a page at the top of the screen stands alone', () {
    expect(at('one', report(on: ['p2', 'x'], clear: 1, before: ['p1'])), '2');
    expect(
      at('one', report(on: ['s', 'p2', 'p3'], clear: 2, before: ['p1'])),
      '2–3',
    );
  });

  test('a page runs on into the next file', () {
    expect(at('two', report()), '3');
    expect(at('two', report(on: ['p4'])), '3–4');
    // A file with none of the pages needs no report.
    expect(at('notes'), '3');
  });

  test('before the first printed page there is none', () {
    expect(at('cover'), isNull);
    expect(at('preface', report()), isNull);
    expect(at('preface', report(on: ['pxi'])), 'xi');
  });

  test('a file that is a page', () {
    expect(at('plate 1'), '5');
    expect(at('plate%201'), '5');
    expect(list.ofFile('OEBPS/one.xhtml'), '1–3');
    expect(list.ofFile('OEBPS/plate%201.xhtml'), '5');
    expect(list.ofFile('OEBPS/cover.xhtml'), isNull);
  });

  test('says nothing when it cannot know', () {
    expect(at('one'), isNull);
    // The plugin's own guess, as on iOS.
    expect(at('one', '2'), isNull);
    expect(at('one', 'cafe:{'), isNull);
    expect(at('one', report(before: ['x'], more: true)), isNull);
    expect(at('elsewhere', report()), isNull);
    expect(PrintPageList(const [], const []).isEmpty, isTrue);
  });
}
