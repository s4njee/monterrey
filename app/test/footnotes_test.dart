import 'package:flutter_test/flutter_test.dart';
import 'package:monterrey/reader/footnotes.dart';
import 'package:monterrey/reader/jump_back.dart';

const _xhtml = '''<?xml version="1.0" encoding="utf-8"?>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
<body>%s</body></html>''';

String _doc(String body) => _xhtml.replaceFirst('%s', body);

void main() {
  group('footnotes (PR-7)', () {
    test('an EPUB 3 footnote in the same chapter', () {
      final chapter = _doc(
        '''
<p>The ship sailed<a epub:type="noteref" href="#fn1">1</a> at dawn.</p>
<aside epub:type="footnote" id="fn1"><p>1. In 1851, from Nantucket&nbsp;harbour.</p></aside>''',
      );
      final note = footnoteIn(
        target: chapter,
        targetHref: 'OEBPS/ch1.xhtml#fn1',
        source: chapter,
      );
      expect(note?.text, '1. In 1851, from Nantucket harbour.');
    });

    test('a Standard Ebooks endnote, without its backlink', () {
      final notes = _doc('''
<section epub:type="endnotes"><ol>
<li id="note-1" epub:type="endnote"><p>A whale’s <i>spout</i> is mostly air.
<a href="chapter-1.xhtml#noteref-1" epub:type="backlink">↩</a></p></li>
</ol></section>''');
      final note = footnoteIn(
        target: notes,
        targetHref: 'epub/text/endnotes.xhtml#note-1',
      );
      expect(note?.text, 'A whale’s spout is mostly air.');
    });

    test('an EPUB 2 marker in superscript points at a short paragraph', () {
      final chapter = _doc(
        '<p>As shown<sup><a href="notes.xhtml#n3" id="r3">3</a></sup>.</p>',
      );
      final notes = _doc('''
<h1>Notes</h1>
<p><a id="n3" href="chapter.xhtml#r3">3</a> Measured at 25 degrees.</p>
<p><a id="n4" href="chapter.xhtml#r4">4</a> Another.</p>''');
      final note = footnoteIn(
        target: notes,
        targetHref: 'notes.xhtml#n3',
        source: chapter,
      );
      expect(note?.text, '3 Measured at 25 degrees.');
    });

    test('a link to a figure or a chapter is not a note', () {
      final chapter = _doc(
        '<p>See <a href="ch3.xhtml#fig3-1">Figure 3.1</a> and '
        '<a href="ch4.xhtml#start">Chapter 4</a>.</p>',
      );
      final ch3 = _doc(
        '<figure id="fig3-1"><img src="a.png"/>'
        '<figcaption>Figure 3.1 The cycle.</figcaption></figure>',
      );
      final ch4 = _doc(
        '<section id="start"><h1>Chapter 4</h1><p>Text.</p></section>',
      );
      expect(
        footnoteIn(
          target: ch3,
          targetHref: 'ch3.xhtml#fig3-1',
          source: chapter,
        ),
        isNull,
      );
      expect(
        footnoteIn(target: ch4, targetHref: 'ch4.xhtml#start', source: chapter),
        isNull,
      );
    });

    test('the backlink from a note to the text is not a note', () {
      final notes = _doc(
        '<li id="note-1" epub:type="endnote"><p>Note. '
        '<a href="ch1.xhtml#noteref-1" epub:type="backlink">↩</a></p></li>',
      );
      final chapter = _doc(
        '<p>Text<a id="noteref-1" epub:type="noteref" '
        'href="endnotes.xhtml#note-1">1</a> goes on for a while here.</p>',
      );
      expect(
        footnoteIn(
          target: chapter,
          targetHref: 'ch1.xhtml#noteref-1',
          source: notes,
        ),
        isNull,
      );
    });

    test('a link without a fragment, or a broken document, is not a note', () {
      expect(
        footnoteIn(target: _doc('<p>x</p>'), targetHref: 'a.xhtml'),
        isNull,
      );
      expect(
        footnoteIn(target: '<p>unclosed', targetHref: 'a.xhtml#x'),
        isNull,
      );
    });
  });

  group('jump back (PR-6)', () {
    Map<String, dynamic> at(int position) => {
      'href': 'ch.xhtml',
      'locations': {'position': position},
    };

    test('returns to each place in turn, newest first', () {
      final back = JumpBack()
        ..left(at(45))
        ..left(at(120));
      expect(back.take(), at(120));
      expect(back.take(), at(45));
      expect(back.take(), isNull);
    });

    test('the same page twice is kept once; coming back by hand drops it', () {
      final back = JumpBack()
        ..left(at(45))
        ..left(at(45));
      expect(back.target, at(45));
      back.arrived(at(46));
      expect(back.target, at(45));
      back.arrived(at(45));
      expect(back.isEmpty, isTrue);
    });

    test('keeps the newest places only', () {
      final back = JumpBack(limit: 3);
      for (var p = 1; p <= 5; p++) {
        back.left(at(p));
      }
      expect(
        [back.take(), back.take(), back.take(), back.take()],
        [at(5), at(4), at(3), null],
      );
    });
  });
}
