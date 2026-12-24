import 'pdf_flow.dart';
import 'read_aloud.dart';
import 'read_aloud_rules.dart';

/// A sentence of a PDF: its page, and where it is in the page's text, when
/// that's known. A scan's words can't be pointed to.
class PdfSentence {
  const PdfSentence(this.page, this.index, this.text, this.start, this.end);

  final int page;
  final int index;
  final String text;
  final int? start;
  final int? end;
}

final _notSkipped = RegExp(r'[^\s\u00AD\u2010-]', unicode: true);
final _space = RegExp(r'\s');

/// The sentences of a page's running text, with where each is in [value], the
/// text as the page has it. The running text has the same letters in the same
/// order, so the two are followed side by side (web/src/reader/pdfAloud.ts).
List<PdfSentence> pdfSentences(String value, int page) {
  final found = <PdfSentence>[];
  var at = 0;
  for (final paragraph in flowText(value)) {
    final places = List<int?>.filled(paragraph.length, null);
    for (var i = 0; i < paragraph.length; i++) {
      if (_space.hasMatch(paragraph[i])) continue;
      final next = value.indexOf(paragraph[i], at);
      // Only a line's hyphen and white space are left out; anything further
      // on is another letter.
      if (next < 0 || _notSkipped.hasMatch(value.substring(at, next))) continue;
      places[i] = next;
      at = next + 1;
    }
    for (final (start, end) in sentencesOf(paragraph)) {
      final text = speakable(paragraph.substring(start, end));
      if (text.isEmpty) continue;
      final inside = places.sublist(start, end).nonNulls;
      final last = inside.lastOrNull;
      found.add(
        PdfSentence(
          page,
          found.length,
          text,
          inside.firstOrNull,
          last == null ? null : last + 1,
        ),
      );
    }
  }
  return found;
}

/// The sentences of a PDF, page by page, for [SentenceAloud].
class PdfSentences extends SentenceSource<PdfSentence> {
  PdfSentences({
    required this.total,
    required this.here,
    required this.text,
    required this.shown,
    required this.chapterOf,
  });

  final int total;

  /// The page being shown, from 1.
  final int Function() here;
  final Future<String> Function(int page) text;
  final Future<void> Function(PdfSentence? said) shown;
  final Object? Function(int page) chapterOf;

  final _read = <int, Future<List<PdfSentence>>>{};

  Future<List<PdfSentence>> _on(int page) {
    final kept = _read[page] ??= text(page).then((t) => pdfSentences(t, page));
    if (_read.length > 6) _read.remove(_read.keys.first);
    return kept;
  }

  Future<PdfSentence?> _from(int page, int step) async {
    for (var next = page; next >= 1 && next <= total; next += step) {
      final said = await _on(next);
      if (said.isNotEmpty) return step > 0 ? said.first : said.last;
    }
    return null;
  }

  @override
  Future<PdfSentence?> first() => _from(here(), 1);

  @override
  Future<PdfSentence?> after(PdfSentence said) async =>
      (await _on(said.page)).elementAtOrNull(said.index + 1) ??
      await _from(said.page + 1, 1);

  @override
  Future<PdfSentence?> before(PdfSentence said) async => said.index > 0
      ? (await _on(said.page))[said.index - 1]
      : await _from(said.page - 1, -1);

  @override
  String words(PdfSentence said) => said.text;

  @override
  Future<void> show(PdfSentence? said) => shown(said);

  @override
  Future<Object?> chapter(PdfSentence said) async => chapterOf(said.page);
}
