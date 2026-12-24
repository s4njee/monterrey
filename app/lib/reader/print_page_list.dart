import 'dart:convert';

/// How much of its file the screen shows, from 0 to 1, in what the page
/// reported (screen-span.js); null when it didn't say.
double? screenSpan(Object? report) =>
    (_screenReport(report)?['span'] as num?)?.toDouble();

/// The ids that start on the screen, or null when it didn't say.
Set<String>? screenIds(Object? report) =>
    (_screenReport(report)?['ids'] as List?)?.whereType<String>().toSet();

Map<String, dynamic>? _screenReport(Object? report) {
  if (report is! String || !report.startsWith(PrintPageList._prefix)) {
    return null;
  }
  try {
    return jsonDecode(report.substring(PrintPageList._prefix.length))
        as Map<String, dynamic>;
  } on FormatException {
    return null;
  }
}

/// An EPUB's page list: where each page of the print edition starts (B4.3).
class PrintPageList {
  /// [pages] are the list's entries, as (href, number); [files] are the
  /// book's files in reading order.
  PrintPageList(List<(String, String)> pages, List<String> files)
    : labels = [for (final page in pages) page.$2.trim()] {
    for (final (i, file) in files.indexed) {
      _order.putIfAbsent(_split(file).$1, () => i);
    }
    for (final (i, page) in pages.indexed) {
      if (labels[i].isEmpty) continue;
      final (file, id) = _split(page.$1);
      final at = _order[file];
      if (at == null) continue;
      final starts = _starts.putIfAbsent(at, () => {});
      starts.putIfAbsent(id, () => i);
    }
  }

  final List<String> labels;
  final _order = <String, int>{};

  /// By file, then by id in it ('' for the file's own start): the page.
  final _starts = <int, Map<String, int>>{};

  bool get isEmpty => _starts.isEmpty;

  /// The printed page or pages on the screen, such as "213" or "213–214", or
  /// null when that isn't known. [report] is what printed-page.js says about
  /// the screen, in the file [href].
  String? onScreen(String href, Object? report) {
    final file = _order[_split(href).$1];
    if (file == null) return null;
    final starts = _starts[file] ?? const <String, int>{};
    // Text that begins in this file before any of its pages is still on the
    // last page of the files before it.
    final carried = starts[''] ?? _lastBefore(file);
    if (starts.keys.every((id) => id.isEmpty)) return _label(carried, carried);

    if (report is! String || !report.startsWith(_prefix)) return null;
    final Map<String, dynamic> marks;
    try {
      marks = jsonDecode(report.substring(_prefix.length));
    } on FormatException {
      return null;
    }
    int? before;
    // Reported without its ids: how much of the file the screen shows only.
    if (marks['before'] is! List) return null;
    for (final id in marks['before'] as List) {
      if ((before = starts[id]) != null) break;
    }
    if (before == null && marks['more'] != true) before = carried;

    final on = marks['on'] as List;
    final first = on.indexWhere(starts.containsKey);
    if (first < 0) return _label(before, before);
    final last = on.lastIndexWhere(starts.containsKey);
    final alone = first < (marks['clear'] as num);
    return _label(
      alone ? starts[on[first]] : before ?? starts[on[first]],
      starts[on[last]],
    );
  }

  /// A fixed-layout book's printed page: its files are its pages.
  String? ofFile(String href) {
    final file = _order[_split(href).$1];
    if (file == null) return null;
    final here = _starts[file]?.values;
    if (here == null) return null;
    return _label(here.first, here.last);
  }

  int? _lastBefore(int file) {
    int? nearest;
    for (final at in _starts.keys) {
      if (at < file && (nearest == null || at > nearest)) nearest = at;
    }
    return nearest == null ? null : _starts[nearest]!.values.last;
  }

  String? _label(int? from, int? to) {
    if (from == null || to == null) return null;
    final a = labels[from], b = labels[to];
    return a == b ? a : '$a–$b';
  }

  static const _prefix = 'cafe:';

  static (String, String) _split(String href) {
    final hash = href.indexOf('#');
    String plain(String s) {
      try {
        return Uri.decodeComponent(s);
      } on ArgumentError {
        return s;
      }
    }

    final file = plain(hash < 0 ? href : href.substring(0, hash));
    return (
      file.startsWith('/') ? file.substring(1) : file,
      hash < 0 ? '' : plain(href.substring(hash + 1)),
    );
  }
}
