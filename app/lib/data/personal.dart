// What a reader keeps for themselves (backlog B10.3–B10.9): the home page's
// shelves, reading lists, ratings and the dates they read a book, statistics.
import 'models.dart';
import 'series.dart';

/// A shelf of the home page, in the reader's order.
class HomeShelf {
  const HomeShelf(this.json);

  final Json json;
  String get id => json['id'] as String;
  String get name => json['name'] as String? ?? '';
  bool get hidden => json['hidden'] == true;

  /// The listing it opens, '' when it has none.
  String get query => json['query'] as String? ?? '';
  List<Book> get books => [
    for (final book in (json['books'] as List? ?? []).cast<Json>()) Book(book),
  ];
  List<SeriesSummary> get series => [
    for (final s in (json['series'] as List? ?? []).cast<Json>())
      SeriesSummary(s),
  ];
}

// --- reading lists (B10.6) ---

class ListEntry {
  const ListEntry(this.json);
  ListEntry.of(Book book) : this({'bookId': book.id});

  final Json json;
  Book? get book => switch (json['book']) {
    final Json book => Book(book),
    _ => null,
  };
  String _text(String key) => json[key] as String? ?? '';
  String get bookId => _text('bookId');
  String get series => _text('series');

  /// What a missing entry is looked for by: "Paper Garden #12 (1994)".
  String get name => [
    series,
    if (_text('volume').isNotEmpty && _text('volume') != _text('year'))
      'Vol. ${_text('volume')}',
    if (_text('number').isNotEmpty) '#${_text('number')}',
    if (_text('year').isNotEmpty) '(${_text('year')})',
  ].where((part) => part.isNotEmpty).join(' ');

  Json get value => {
    for (final key in ['bookId', 'series', 'number', 'volume', 'year'])
      key: _text(key),
  };

  /// The entry standing for [book] instead.
  ListEntry fixed(Book book) =>
      ListEntry({'bookId': book.id, 'book': book.json});
}

class ReadingList {
  ReadingList(this.json);

  final Json json;
  String get id => json['id'] as String;
  String get name => json['name'] as String? ?? '';
  String get description => json['description'] as String? ?? '';
  bool get mine => json['mine'] == true;
  bool get shared => json['shared'] == true;
  int get entries => json['entries'] as int? ?? 0;
  int get books => json['books'] as int? ?? 0;
  int get finished => json['finished'] as int? ?? 0;
  Book get art => Book({'id': id, 'title': name, 'cover': json['cover']});

  /// The next unread entry, null when all are read. Only with [items].
  Book? get next => switch (json['continue']) {
    final Json book => Book(book),
    _ => null,
  };
  late final List<ListEntry> items = [
    for (final item in (json['items'] as List? ?? []).cast<Json>())
      ListEntry(item),
  ];

  String get summary => [
    bookCount(entries),
    if (finished > 0) '$finished read',
    if (entries > books) '${entries - books} missing',
    if (!mine) 'From ${json['owner']}' else if (shared) 'Shared',
  ].join(' · ');
}

/// [list] with the item at [from] moved to [to].
List<T> movedItem<T>(List<T> list, int from, int to) {
  if (to < 0 || to >= list.length || from == to) return list;
  final next = [...list];
  next.insert(to, next.removeAt(from));
  return next;
}

// --- ratings and the diary (B10.8) ---

typedef Review = ({int rating, String text});

const _months = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];
const monthNames = [
  'January',
  'February',
  'March',
  'April',
  'May',
  'June',
  'July',
  'August',
  'September',
  'October',
  'November',
  'December',
];

String dayText(DateTime day) =>
    '${day.day} ${_months[day.month - 1]} ${day.year}';

/// One time a book was read: when it began, and ended or was stopped.
class Reading {
  const Reading(this.id, {this.startedAt, this.finishedAt, this.stoppedAt});

  factory Reading.fromJson(String id, Json json) => Reading(
    id,
    startedAt: json['startedAt'] as int?,
    finishedAt: json['finishedAt'] as int?,
    stoppedAt: json['stoppedAt'] as int?,
  );

  final String id;
  final int? startedAt;
  final int? finishedAt;
  final int? stoppedAt;

  int? get endedAt => finishedAt ?? stoppedAt;
  Json get value => {
    'startedAt': ?startedAt,
    'finishedAt': ?finishedAt,
    'stoppedAt': ?stoppedAt,
  };

  String get text {
    final start = startedAt == null
        ? null
        : dayText(DateTime.fromMillisecondsSinceEpoch(startedAt!));
    final end = endedAt == null
        ? null
        : dayText(DateTime.fromMillisecondsSinceEpoch(endedAt!));
    final stopped = stoppedAt != null;
    if (end == null) return start == null ? '' : 'Reading since $start';
    if (start == null) return '${stopped ? 'Stopped' : 'Finished'} $end';
    if (start == end) return '${stopped ? 'Stopped' : 'Read'} on $end';
    return '$start to $end${stopped ? ', stopped' : ''}';
  }
}

// --- statistics (B10.9) ---

class ReadingStats {
  const ReadingStats(this.json);

  final Json json;
  int get year => json['year'] as int;
  Json get _total => json['total'] as Json? ?? const {};
  int get seconds => _total['seconds'] as int? ?? 0;
  int get pages => _total['pages'] as int? ?? 0;
  int get finished => _total['finished'] as int? ?? 0;
  int get currentStreak => json['currentStreak'] as int? ?? 0;
  int get longestStreak => json['longestStreak'] as int? ?? 0;
  List<Json> _list(String key) => (json[key] as List? ?? []).cast<Json>();
  List<Json> get days => _list('days');
  List<Json> get years => _list('years');
  List<Json> get authors => _list('authors');
  List<Json> get books => _list('finished');

  /// Seconds and pages of each month of the year.
  List<({int seconds, int pages})> get months {
    final months = List.filled(12, (seconds: 0, pages: 0));
    for (final day in days) {
      final month = int.parse((day['day'] as String).substring(5, 7)) - 1;
      months[month] = (
        seconds: months[month].seconds + (day['seconds'] as int),
        pages: months[month].pages + (day['pages'] as int),
      );
    }
    return months;
  }
}

String readingTime(int seconds) {
  final minutes = (seconds / 60).round();
  if (seconds > 0 && minutes == 0) return 'under a minute';
  if (minutes < 60) return '$minutes min';
  final hours = minutes ~/ 60;
  return hours < 100 && minutes % 60 > 0
      ? '${hours}h ${minutes % 60}m'
      : '${hours}h';
}
