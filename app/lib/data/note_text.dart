/// A note's text (B7.2): Markdown's line breaks, bold, italics, lists and
/// links, and nothing else. The web's and the desktop's rules are the same
/// (web/src/reader/noteText.ts); the cases are in design/note-text.json.
library;

class NoteRun {
  NoteRun(this.text, {this.bold = false, this.italic = false, this.link});
  final String text;
  final bool bold;
  final bool italic;
  final String? link;

  NoteRun _with({
    required String text,
    bool bold = false,
    bool italic = false,
    String? link,
  }) => NoteRun(
    text,
    bold: this.bold || bold,
    italic: this.italic || italic,
    link: this.link ?? link,
  );

  bool _like(NoteRun other) =>
      bold == other.bold && italic == other.italic && link == other.link;
}

enum NoteBlockKind { text, bullets, numbers }

class NoteBlock {
  NoteBlock(this.kind, {this.start});
  final NoteBlockKind kind;

  /// A numbered list's first number.
  final int? start;
  final List<List<NoteRun>> lines = [];
}

final _bullet = RegExp(r'^\s*[-*•]\s+(\S.*)$');
final _number = RegExp(r'^\s*(\d{1,3})[.)]\s+(\S.*)$');

/// An escape, bold and italics, bold, italics twice, a link, and an address
/// by itself.
final _marks = RegExp(
  r'\\([\\*_[\]])|\*\*\*(\S(?:.*?\S)?)\*\*\*|\*\*(\S(?:.*?\S)??)\*\*(?!\*(?!\*))|\*([^\s*](?:[^*]*[^\s*])?)\*|_([^\s_](?:[^_]*[^\s_])?)_|\[([^\]]+)\]\(((?:https?://|mailto:)[^\s()]+)\)|(https?://[^\s<>]+)',
);
final _letter = RegExp(r'[\p{L}\p{N}]', unicode: true);
final _afterAddress = RegExp(r'''[.,;:!?)'"\]*_]+$''');

List<NoteRun> _runs(String text, NoteRun style) {
  final out = <NoteRun>[];
  void add(NoteRun run) {
    if (out.isNotEmpty && out.last._like(run)) {
      out.last = run._with(text: out.last.text + run.text);
    } else {
      out.add(run);
    }
  }

  var at = 0;
  var from = 0;
  bool letterAt(int index) =>
      index >= 0 && index < text.length && _letter.hasMatch(text[index]);
  void plain(int end) {
    if (end > at) add(style._with(text: text.substring(at, end)));
  }

  while (true) {
    final match = _marks.allMatches(text, from).firstOrNull;
    if (match == null) break;
    final slanted = match[4] ?? match[5];
    // 2*3*4 and snake_case_name are what they look like.
    if (slanted != null && (letterAt(match.start - 1) || letterAt(match.end))) {
      from = match.start + 1;
      continue;
    }
    plain(match.start);
    at = match.end;
    if (match[1] case final escaped?) {
      add(style._with(text: escaped));
    } else if (match[2] case final both?) {
      _runs(both, style._with(text: '', bold: true, italic: true)).forEach(add);
    } else if (match[3] case final bold?) {
      _runs(bold, style._with(text: '', bold: true)).forEach(add);
    } else if (slanted != null) {
      _runs(slanted, style._with(text: '', italic: true)).forEach(add);
    } else if (match[6] case final label?) {
      _runs(label, style._with(text: '', link: match[7])).forEach(add);
    } else {
      final link = match[8]!.replaceFirst(_afterAddress, '');
      add(style._with(text: link, link: link));
      at = match.start + link.length;
    }
    from = at;
  }
  plain(text.length);
  return out;
}

List<NoteBlock> noteBlocks(String note) {
  final blocks = <NoteBlock>[];
  NoteBlock? open;
  for (final line in note.split(RegExp(r'\r\n?|\n'))) {
    if (line.trim().isEmpty) {
      open = null;
      continue;
    }
    final dot = _bullet.firstMatch(line);
    final count = dot == null ? _number.firstMatch(line) : null;
    final kind = dot != null
        ? NoteBlockKind.bullets
        : count != null
        ? NoteBlockKind.numbers
        : NoteBlockKind.text;
    if (open?.kind != kind) {
      open = NoteBlock(
        kind,
        start: count == null ? null : int.parse(count[1]!),
      );
      blocks.add(open);
    }
    open!.lines.add(_runs(dot?[1] ?? count?[2] ?? line.trim(), NoteRun('')));
  }
  return blocks;
}

enum NoteMark { bold, italic, list, link }

/// What a button beside a note does to the words chosen in it: a mark is put
/// on, or taken off again.
({String text, int start, int end}) markNote(
  String text,
  int start,
  int end,
  NoteMark mark,
) {
  if (mark == NoteMark.list) {
    final from = start == 0 ? 0 : text.lastIndexOf('\n', start - 1) + 1;
    final next = text.indexOf('\n', end);
    final to = next < 0 ? text.length : next;
    final lines = text.substring(from, to).split('\n');
    final listed = lines.every((line) => line.startsWith('- '));
    final changed = lines
        .map((line) => listed ? line.substring(2) : '- $line')
        .join('\n');
    return (
      text: text.replaceRange(from, to, changed),
      start: from,
      end: from + changed.length,
    );
  }
  while (start < end && text[start].trim().isEmpty) {
    start++;
  }
  while (end > start && text[end - 1].trim().isEmpty) {
    end--;
  }
  final words = text.substring(start, end);
  if (mark == NoteMark.link) {
    final at = start + words.length + 3;
    return (
      text: text.replaceRange(start, end, '[$words](https://)'),
      start: at,
      end: at + 8,
    );
  }
  final sign = mark == NoteMark.bold ? '**' : '*';
  final width = sign.length;
  if (words.isNotEmpty &&
      start >= width &&
      text.startsWith(sign, start - width) &&
      text.startsWith(sign, end)) {
    return (
      text: text.replaceRange(start - width, end + width, words),
      start: start - width,
      end: end - width,
    );
  }
  return (
    text: text.replaceRange(start, end, '$sign$words$sign'),
    start: start + width,
    end: end + width,
  );
}
