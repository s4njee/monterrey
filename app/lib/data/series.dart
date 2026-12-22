// A series (backlog B10.1): its summary and page from the server, how the page
// sorts and labels its books (design/series-page.json), and the same made from
// downloaded books when the server can't be reached.
import 'models.dart';

class SeriesSummary {
  const SeriesSummary(this.json);

  final Json json;
  String get id => json['id'] as String;
  String get name => json['name'] as String? ?? '';
  String get library => json['library'] as String? ?? '';

  /// Its library's kind: books, comics or manga.
  String get kind => json['kind'] as String? ?? 'books';
  int get books => json['books'] as int? ?? 0;
  int get finished => json['finished'] as int? ?? 0;
  int get started => json['started'] as int? ?? 0;

  /// Books added since the reader last looked, in a series they read (B10.14).
  int get fresh => json['new'] as int? ?? 0;
  double get progress =>
      ((json['progression'] as num?) ?? 0).clamp(0, 1).toDouble();
  bool get done => finished >= books;

  /// Its cover, asked for as a book's is.
  Book get art => Book({'id': id, 'title': name, 'cover': json['cover']});

  String get years {
    final first = json['firstYear'] as int?;
    final last = json['lastYear'] as int?;
    if (first == null) return '';
    return last == null || last == first ? '$first' : '$first–$last';
  }

  /// "2 of 12 read", "Finished" or "12 books".
  String get count => done
      ? 'Finished'
      : finished > 0
      ? '$finished of $books read'
      : bookCount(books);
}

String bookCount(int books) => '$books ${books == 1 ? 'book' : 'books'}';

class SeriesDetail extends SeriesSummary {
  SeriesDetail(super.json);

  String get description => json['description'] as String? ?? '';

  /// The book to go on with, null when all are finished.
  Book? get next => switch (json['continue']) {
    final Json book => Book(book),
    _ => null,
  };
  late final List<Book> items = [
    for (final book in (json['items'] as List? ?? []).cast<Json>()) Book(book),
  ];

  /// The same series with [books] as they stand on this device, and what's read
  /// of it counted from them.
  SeriesDetail withBooks(List<Book> books) => SeriesDetail({
    ...json,
    ..._reading(books),
    'items': [for (final book in books) book.json],
  });
}

/// What's read of a series, from its [books] in reading order.
Json _reading(List<Book> books) => {
  'books': books.length,
  'finished': books.where((b) => b.status == 'finished').length,
  'started': books
      .where(
        (b) =>
            b.status != 'finished' &&
            b.status != 'stopped' &&
            (b.opened > 0 || b.progress > 0),
      )
      .length,
  'progression': books.isEmpty
      ? 0
      : books.fold(
              0.0,
              (sum, b) => sum + (b.status == 'finished' ? 1 : b.progress),
            ) /
            books.length,
  'continue': continueSeries(books)?.json,
};

/// The section of a series page a book is listed in.
String seriesSection(Book book, String kind) {
  if (book.special) return 'Specials';
  if (kind == 'books') return 'Books';
  if (book.volume != null && book.chapter == null) return 'Volumes';
  return kind == 'manga' ? 'Chapters' : 'Issues';
}

/// Books already in reading order, in the sections they come in.
List<(String, List<Book>)> seriesSections(Iterable<Book> books, String kind) {
  final sections = <String, List<Book>>{};
  for (final book in books) {
    (sections[seriesSection(book, kind)] ??= []).add(book);
  }
  return [for (final e in sections.entries) (e.key, e.value)];
}

/// 14.5 as "14.5" and 3.0 as "3".
String numberText(double n) => n == n.roundToDouble() ? '${n.round()}' : '$n';

/// A book's short name in its series: "Vol. 2", "Ch. 14.5", "#183", or its title.
String seriesLabel(Book book, String kind) {
  if (book.special || kind == 'books') return book.title;
  if (book.chapter case final chapter?) return 'Ch. ${numberText(chapter)}';
  if (book.volume case final volume?) return 'Vol. ${numberText(volume)}';
  if (book.seriesIndex case final index?) return '#${numberText(index)}';
  return book.title;
}

const _mostRanges = 6;

/// "You have 1–12 and 14" when whole numbers are missing in between, else ''.
String haveText(Iterable<double?> numbers) {
  final whole = {
    for (final n in numbers)
      if (n != null && n == n.roundToDouble()) n.round(),
  }.toList()..sort();
  final ranges = <(int, int)>[];
  for (final n in whole) {
    if (ranges.isNotEmpty && ranges.last.$2 + 1 == n) {
      ranges.last = (ranges.last.$1, n);
    } else {
      ranges.add((n, n));
    }
  }
  if (ranges.length < 2) return '';
  if (ranges.length > _mostRanges) {
    return 'You have ${whole.length} of ${whole.first}–${whole.last}';
  }
  final text = [for (final (a, b) in ranges) a == b ? '$a' : '$a–$b'];
  return 'You have ${text.take(text.length - 1).join(', ')} and ${text.last}';
}

/// A series' reading order, as the server's (server/internal/store/series.go):
/// volumes, each before its chapters, then the rest, then specials.
int bySeriesOrder(Book a, Book b) {
  int missing(Object? x, Object? y) =>
      (x == null ? 1 : 0) - (y == null ? 1 : 0);
  for (final order in [
    (a.special ? 1 : 0) - (b.special ? 1 : 0),
    missing(a.volume, b.volume),
    (a.volume ?? 0).compareTo(b.volume ?? 0),
    missing(b.chapter, a.chapter),
    missing(a.seriesIndex, b.seriesIndex),
    (a.seriesIndex ?? 0).compareTo(b.seriesIndex ?? 0),
    (a.year ?? 9999) - (b.year ?? 9999),
    (a.month ?? 0) - (b.month ?? 0),
    a.title.toLowerCase().compareTo(b.title.toLowerCase()),
  ]) {
    if (order != 0) return order;
  }
  return a.id.compareTo(b.id);
}

/// The book to go on with, from a series in reading order: the one opened last
/// if it isn't done, else the first after it that isn't, else the first at all.
Book? continueSeries(List<Book> books) {
  bool done(Book b) => b.status == 'finished' || b.status == 'stopped';
  var last = -1;
  for (final (i, book) in books.indexed) {
    if (book.opened > 0 && (last < 0 || book.opened > books[last].opened)) {
      last = i;
    }
  }
  return books.skip(last < 0 ? 0 : last).where((b) => !done(b)).firstOrNull ??
      books.where((b) => !done(b)).firstOrNull;
}

/// What comes after [book] in its series, from [books] on this device; the
/// server's rule: specials follow only specials, and a comic's issues don't
/// follow its collected volumes.
Book? nextOf(Book book, Iterable<Book> books, String kind) {
  if (book.seriesId.isEmpty) return null;
  final series = [
    for (final other in books)
      if (other.seriesId == book.seriesId) other,
  ]..sort(bySeriesOrder);
  final at = series.indexWhere((other) => other.id == book.id);
  if (at < 0 || at + 1 >= series.length) return null;
  final next = series[at + 1];
  if (next.special != book.special ||
      kind != 'manga' && (next.volume == null) != (book.volume == null)) {
    return null;
  }
  return next;
}

/// A series made from the downloaded [books] of one, for reading offline.
SeriesDetail seriesFrom(Iterable<Book> books, String library, String kind) {
  final items = books.toList()..sort(bySeriesOrder);
  final first = items.first;
  final years = [for (final b in items) ?b.year]..sort();
  return SeriesDetail({
    'id': first.seriesId,
    'name': first.series,
    'library': library,
    'kind': kind,
    ..._reading(items),
    if (years.isNotEmpty) ...{'firstYear': years.first, 'lastYear': years.last},
    'cover': first.json['cover'],
    'items': [for (final b in items) b.json],
  });
}
