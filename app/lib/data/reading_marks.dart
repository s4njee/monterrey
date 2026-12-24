import 'dart:convert';
import 'dart:math';

import 'models.dart';
import 'notes_export.dart';
import 'reading_sync.dart';
import 'sync_journal.dart';

/// Bookmarks and page notes, in any format. They sync as `mark` changes (PR-8).
enum ReadingMarkKind { bookmark, pageNote }

class ReadingMark {
  const ReadingMark({
    required this.id,
    required this.kind,
    required this.locator,
    required this.createdAt,
    required this.updatedAt,
    this.note = '',
    this.tags = const [],
  });

  final String id;
  final ReadingMarkKind kind;
  final Json locator;
  final String note;

  /// A page note's (B7.3).
  final List<String> tags;
  final int createdAt;
  final int updatedAt;
}

/// A synced mark, or null for a deletion or one this build can't read.
ReadingMark? readingMarkFromSync(SyncRecord record) {
  final value = record.value;
  final kind = ReadingMarkKind.values
      .where((k) => k.name == value['kind'])
      .firstOrNull;
  final locator = value['locator'];
  if (value['deleted'] == true || kind == null || locator is! Json) return null;
  return ReadingMark(
    id: record.id,
    kind: kind,
    locator: locator,
    note: value['note'] as String? ?? '',
    tags: noteTags(value),
    createdAt: value['createdAt'] as int? ?? record.updatedAt,
    updatedAt: record.updatedAt,
  );
}

Json readingMarkValue(
  ReadingMarkKind kind,
  Json locator,
  String note,
  int createdAt, {
  List<String>? tags,
}) => {
  'kind': kind.name,
  'locator': locator,
  'note': note,
  'tags': ?tags,
  'createdAt': createdAt,
  'deleted': false,
};

bool hasReadingAnchor(Json? locator) =>
    (locator?['href'] as String?)?.trim().isNotEmpty == true;

/// The page being shown: page numbers for comics, PDFs and fixed layouts;
/// otherwise a file and how far through it the screen starts and ends. The end
/// is null until the page has said how much of it is shown.
class ShownPage {
  const ShownPage.pages(this.positions) : href = '', start = 0, end = null;
  const ShownPage.text(this.href, this.start, this.end) : positions = null;

  final List<int>? positions;
  final String href;
  final double start;
  final double? end;
}

/// Room for rounding in a place saved by another client.
const _nearly = 0.0005;

/// Whether a mark at [locator] is on the page being shown (B4.2). It's the web
/// reader's rule too (web/src/reader/marks.ts); the cases are in
/// design/reading-tools.json.
bool markShown(ShownPage? page, Json locator) {
  if (page == null) return false;
  if (page.positions case final positions?) {
    return positions.contains(locatorPosition(locator));
  }
  if (locatorHref(locator) != locatorHref({'href': page.href})) return false;
  final at = ((locator['locations'] as Json?)?['progression'] as num? ?? 0)
      .toDouble();
  final end = page.end;
  if (end == null) return (at - page.start).abs() <= _nearly;
  return at >= page.start - _nearly && (at < end - _nearly || end >= 1);
}

/// The same place should toggle a single bookmark. Keep EPUB offsets distinct
/// even when several screens share a Readium position after a font change.
String bookmarkAnchor(Book book, Json locator) {
  final position = locatorPosition(locator);
  if (book.paged && position != null && position > 0) {
    return 'page:$position';
  }
  final locations = locator['locations'] as Json?;
  final offset = locations?['progression'] as num?;
  return jsonEncode([
    locatorHref(locator),
    position,
    if (offset != null && offset.isFinite)
      offset.toStringAsFixed(6)
    else if (locations?['fragments'] case final List<dynamic> fragments)
      fragments,
    if (offset == null && position == null) locations?['totalProgression'],
  ]);
}

int? markPosition(Book book, Json locator) {
  final position = locatorPosition(locator);
  if (position != null && position > 0) return position;
  final total = (locator['locations'] as Json?)?['totalProgression'] as num?;
  if (total == null || !total.isFinite || book.pageCount < 1) return null;
  return (total * book.pageCount).round().clamp(1, book.pageCount);
}

String markLocationLabel(Book book, Json locator) {
  final position = markPosition(book, locator);
  final title = (locator['title'] as String?)?.trim();
  if (position == null) {
    return title != null && title.isNotEmpty ? title : 'Saved position';
  }
  final chapter = book.chapterAt(position)?.title;
  // A PDF's page by the number it prints (PR-5).
  final labels = book.pageLabels;
  final page = position >= 1 && position <= labels.length
      ? labels[position - 1]
      : '$position';
  return chapter == null || chapter.isEmpty
      ? 'Page $page'
      : 'Page $page · $chapter';
}

String newReadingMarkId() {
  final random = Random.secure();
  return List.generate(
    16,
    (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
}

String highlightQuote(Json locator) =>
    (locator['text'] as Json?)?['highlight'] as String? ?? '';

Json passageLocator(Json locator, String selected) => {
  ...locator,
  'text': {...?(locator['text'] as Json?), 'highlight': selected},
};

/// Re-saving a passage shouldn't create a second highlight or erase a note
/// attached to the same selection. Keep Readium's whole range, not just text.
bool samePassage(Json a, Json b) =>
    locatorHref(a) == locatorHref(b) &&
    a['locations'] != null &&
    _sameJson(a['locations'], b['locations']) &&
    _sameJson(a['text'], b['text']);

bool _sameJson(Object? a, Object? b) {
  if (a is Json && b is Json) {
    return a.length == b.length &&
        a.keys.every((key) => b.containsKey(key) && _sameJson(a[key], b[key]));
  }
  if (a is List && b is List) {
    return a.length == b.length &&
        a.indexed.every((item) => _sameJson(item.$2, b[item.$1]));
  }
  return a == b;
}
