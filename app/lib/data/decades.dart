import 'models.dart';

/// How many comics a listing holds in each decade (1960 is 1960–1969), earliest
/// first, and how many have no date (backlog B9.2).
class Decades {
  const Decades(this.counts, this.undated);

  factory Decades.fromJson(Json json) => Decades([
    for (final d in (json['decades'] as List? ?? []).cast<Json>())
      (d['decade'] as int, d['count'] as int),
  ], json['undated'] as int? ?? 0);

  /// The same counts from [books] on this device, for reading offline.
  factory Decades.of(Iterable<Book> books) {
    final counts = <int, int>{};
    var undated = 0;
    for (final book in books.where((b) => b.comic)) {
      final year = book.year;
      if (year == null) {
        undated++;
      } else {
        counts.update(year ~/ 10 * 10, (n) => n + 1, ifAbsent: () => 1);
      }
    }
    final decades = counts.keys.toList()..sort();
    return Decades([for (final d in decades) (d, counts[d]!)], undated);
  }

  Json get json => {
    'decades': [
      for (final (decade, count) in counts) {'decade': decade, 'count': count},
    ],
    'undated': undated,
  };

  static const none = Decades([], 0);

  final List<(int, int)> counts;
  final int undated;

  bool get isEmpty => counts.isEmpty;
}

/// What the decade row has chosen: a decade ('1960'), 'undated', or '' for every
/// book, and a year in the decade.
typedef DecadeChoice = ({String decade, int? year});

const DecadeChoice everyDecade = (decade: '', year: null);

/// Whether [value] is a decade the server knows, or 'undated'.
bool isDecade(String value) =>
    value == 'undated' || RegExp(r'^[12]\d\d0$').hasMatch(value);

bool inDecade(Book book, DecadeChoice choice) {
  if (choice.decade.isEmpty) return true;
  if (!book.comic) return false;
  final year = book.year;
  if (choice.decade == 'undated') return year == null;
  if (year == null) return false;
  return choice.year == null
      ? year ~/ 10 * 10 == int.parse(choice.decade)
      : year == choice.year;
}

/// Comics as published: by cover date, then series and issue.
int byCoverDate(Book a, Book b) => _first([
  _year(a) - _year(b),
  (a.month ?? 0) - (b.month ?? 0),
  _series(a).compareTo(_series(b)),
  _number(a).compareTo(_number(b)),
  a.title.toLowerCase().compareTo(b.title.toLowerCase()),
]);

/// Each series together, its issues in order.
int bySeries(Book a, Book b) => _first([
  (a.series.isEmpty ? 1 : 0) - (b.series.isEmpty ? 1 : 0),
  _series(a).compareTo(_series(b)),
  _number(a).compareTo(_number(b)),
  _year(a) - _year(b),
  (a.month ?? 0) - (b.month ?? 0),
  a.title.toLowerCase().compareTo(b.title.toLowerCase()),
]);

int _first(List<int> order) => order.firstWhere((n) => n != 0, orElse: () => 0);
int _year(Book book) => book.year ?? 9999;
String _series(Book book) => book.series.toLowerCase();
double _number(Book book) => book.seriesIndex ?? double.infinity;

/// A row of a shelf grouped by series: its heading, or a run of books in it.
typedef ShelfRow = ({String? heading, int start, int count});

/// The rows of [books], already sorted by series, [columns] to a row.
List<ShelfRow> seriesRows(List<Book> books, int columns) {
  final rows = <ShelfRow>[];
  for (var start = 0; start < books.length;) {
    final series = books[start].series;
    var end = start + 1;
    while (end < books.length && books[end].series == series) {
      end++;
    }
    rows.add((
      heading: series.isEmpty ? 'Other comics' : series,
      start: start,
      count: 0,
    ));
    for (; start < end; start += columns) {
      final count = end - start < columns ? end - start : columns;
      rows.add((heading: null, start: start, count: count));
    }
    start = end;
  }
  return rows;
}
