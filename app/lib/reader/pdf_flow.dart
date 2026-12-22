import 'dart:math';

/// A list's item, or a numbered one.
final _item = RegExp(
  r'^([•‣◦▪–—*·]|\(?\d{1,3}[.)]|\(?[a-z][.)])\s',
  unicode: true,
  caseSensitive: false,
);
final _ends = RegExp(r'''[.!?:…。！？]["'”’»)\]]*$''', unicode: true);
final _capital = RegExp(r'^[\p{Lu}\d]', unicode: true);
final _small = RegExp(r'^\p{Ll}', unicode: true);
final _goesOn = RegExp(r'[,;]$', unicode: true);
final _split = RegExp(r'\p{L}[-\u00AD\u2010]$', unicode: true);

/// Written without spaces between words.
final _unspaced = RegExp(
  r'[\p{Script=Han}\p{Script=Hiragana}\p{Script=Katakana}\p{Script=Thai}、。！？]',
  unicode: true,
);

/// A PDF page's lines as running text (backlog B6.7). A PDF only says where its
/// lines are, so paragraphs are worked out from them. The web has the same
/// (web/src/reader/pdfFlow.ts); the cases are in design/pdf-text.json.
List<String> flowText(String text) {
  final lines = [
    for (final line in text.split(RegExp(r'\r\n|\r|\n')))
      line.replaceAll(RegExp(r'\s+', unicode: true), ' ').trim(),
  ];
  final lengths = [
    for (final line in lines)
      if (line.isNotEmpty) line.length,
  ]..sort();
  // A full line's length: some are longer, and headings and last lines shorter.
  final full = lengths.isEmpty
      ? 0
      : lengths[(max(0, lengths.length - 1) * 0.75).floor()];
  final paragraphs = <String>[];
  var last = '';
  for (final line in lines) {
    if (line.isEmpty) {
      last = '';
      continue;
    }
    // The next word would have fitted on it: it ended there on purpose.
    final short = last.length + 1 + line.split(' ').first.length <= full * 0.96;
    final starts =
        last.isEmpty ||
        _item.hasMatch(line) ||
        (short && _ends.hasMatch(last)) ||
        // A short line without an end, before a capital or a figure, is a
        // heading.
        (last.length < full * 0.7 &&
            _capital.hasMatch(line) &&
            !last.endsWith('-') &&
            !_goesOn.hasMatch(last));
    if (starts) {
      paragraphs.add(line);
    } else {
      final before = paragraphs.last;
      final String joined;
      if (_split.hasMatch(before)) {
        joined =
            (_small.hasMatch(line)
                ? before.substring(0, before.length - 1)
                : before) +
            line;
      } else {
        final close =
            _unspaced.hasMatch(before.substring(before.length - 1)) &&
            _unspaced.hasMatch(line.substring(0, 1));
        joined = '$before${close ? '' : ' '}$line';
      }
      paragraphs.last = joined;
    }
    last = line;
  }
  return paragraphs;
}
