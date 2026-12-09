import 'dart:convert';
import 'dart:math';

import 'models.dart';
import 'reading_sync.dart';

/// Marks the server's EPUB highlights endpoint cannot represent.
enum ReadingMarkKind { bookmark, pageNote }

class ReadingMark {
  const ReadingMark({
    required this.id,
    required this.kind,
    required this.locator,
    required this.createdAt,
    required this.updatedAt,
    this.note = '',
  });

  final String id;
  final ReadingMarkKind kind;
  final Json locator;
  final String note;
  final int createdAt;
  final int updatedAt;
}

bool hasReadingAnchor(Json? locator) =>
    (locator?['href'] as String?)?.trim().isNotEmpty == true;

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
  return chapter == null || chapter.isEmpty
      ? 'Page $position'
      : 'Page $position · $chapter';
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
