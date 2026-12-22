// Filters that combine (backlog B10.5): who made a book, what it's about, and
// what it is. They travel to the server, and in a saved filter, as the query of
// a listing, the same on every client (web/src/filters.ts).
import 'models.dart';

/// Roles a book can be browsed by, in the order the Browse page lists them.
const browseRoles = {
  'author': 'Authors',
  'artist': 'Artists',
  'crew': 'Editors and translators',
  'genre': 'Genres',
  'tag': 'Tags',
  'publisher': 'Publishers',
  'character': 'Characters',
  'team': 'Teams',
  'arc': 'Story arcs',
};

/// What a name can be added to a filter as.
const termRoles = {
  'person': 'Person',
  'author': 'Author',
  'artist': 'Artist',
  'genre': 'Genre',
  'tag': 'Tag',
  'publisher': 'Publisher',
  'character': 'Character',
  'team': 'Team',
  'arc': 'Story arc',
};

const filterStatuses = {
  '': 'Any status',
  'unread': 'Not started',
  'reading': 'Reading',
  'want': 'Want to read',
  'finished': 'Finished',
  'stopped': 'Stopped reading',
};
const filterKinds = {
  '': 'Any kind',
  'books': 'Books',
  'comics': 'Comics',
  'manga': 'Manga',
};
const filterFormats = {
  '': 'Any format',
  'epub': 'EPUB',
  'pdf': 'PDF',
  'comics': 'Any comic',
  'cbz': 'CBZ',
  'cbr': 'CBR',
  'cb7': 'CB7',
  'cbt': 'CBT',
  'images': 'Image folder',
};
const filterRatings = {
  '': 'Any rating',
  '5': '5 stars',
  '4': '4 or more',
  '3': '3 or more',
  '2': '2 or more',
  '1': '1 or more',
};

/// Names of the languages books most often say, for a filter's choice; any
/// other keeps its code.
String languageName(String code) =>
    const {
      'ar': 'Arabic',
      'cs': 'Czech',
      'da': 'Danish',
      'de': 'German',
      'el': 'Greek',
      'en': 'English',
      'es': 'Spanish',
      'fi': 'Finnish',
      'fr': 'French',
      'he': 'Hebrew',
      'hi': 'Hindi',
      'hu': 'Hungarian',
      'it': 'Italian',
      'ja': 'Japanese',
      'ko': 'Korean',
      'la': 'Latin',
      'nl': 'Dutch',
      'no': 'Norwegian',
      'pl': 'Polish',
      'pt': 'Portuguese',
      'ru': 'Russian',
      'sv': 'Swedish',
      'ta': 'Tamil',
      'tr': 'Turkish',
      'uk': 'Ukrainian',
      'zh': 'Chinese',
    }[code.toLowerCase()] ??
    code;

typedef Term = ({String role, String name});

/// Filters by one value: kind, format, series (only 'none'), language, yearFrom, yearTo, pagesMin,
/// pagesMax and rating.
const _plain = [
  'kind',
  'format',
  'series',
  'language',
  'yearFrom',
  'yearTo',
  'pagesMin',
  'pagesMax',
  'rating',
];
const _numbers = {'yearFrom', 'yearTo', 'pagesMin', 'pagesMax', 'rating'};
const _mostTerms = 20;

class BookFilters {
  const BookFilters({this.terms = const [], this.values = const {}});

  BookFilters.of(String role, String name)
    : this(terms: [(role: role, name: name)]);

  factory BookFilters.fromQuery(Map<String, List<String>> query) {
    final values = <String, String>{};
    for (final name in _plain) {
      final value = query[name]?.firstOrNull ?? '';
      final ok = switch (name) {
        'kind' => filterKinds.containsKey(value),
        'format' => filterFormats.containsKey(value),
        'language' => value.length <= 35,
        'series' => value == 'none',
        _ => RegExp(r'^[1-9]\d{0,5}$').hasMatch(value),
      };
      if (value.isNotEmpty && ok) values[name] = value;
    }
    return BookFilters(
      terms: [
        for (final role in {...termRoles.keys, ...browseRoles.keys})
          for (final name in query[role] ?? const <String>[])
            if (name.isNotEmpty) (role: role, name: name),
      ].take(_mostTerms).toList(),
      values: values,
    );
  }

  final List<Term> terms;
  final Map<String, String> values;

  String operator [](String name) => values[name] ?? '';
  bool get isEmpty => terms.isEmpty && values.isEmpty;

  Map<String, List<String>> get query => {
    for (final term in terms)
      term.role: [
        for (final other in terms)
          if (other.role == term.role) other.name,
      ],
    for (final name in _plain)
      if (this[name].isNotEmpty) name: [this[name]],
  };

  BookFilters withTerm(String role, String name) =>
      terms.length >= _mostTerms || terms.contains((role: role, name: name))
      ? this
      : BookFilters(
          terms: [...terms, (role: role, name: name)],
          values: values,
        );

  /// With [name] set to [value], or taken off when it's '' or not a number
  /// where one is needed.
  BookFilters withValue(String name, String value) {
    final keep =
        value.isNotEmpty &&
        (!_numbers.contains(name) || RegExp(r'^[1-9]\d{0,5}$').hasMatch(value));
    return BookFilters(
      terms: terms,
      values: {...values, name: value}
        ..removeWhere((k, _) => k == name && !keep),
    );
  }

  /// Each filter in words, with what's left when it's taken off.
  List<(String, BookFilters)> get chips {
    BookFilters without(List<String> names) => BookFilters(
      terms: terms,
      values: {...values}..removeWhere((k, _) => names.contains(k)),
    );
    String range(String from, String to) =>
        from == to ? '$from pages' : '$from–$to pages';
    final yearFrom = this['yearFrom'], yearTo = this['yearTo'];
    final least = this['pagesMin'], most = this['pagesMax'];
    return [
      for (final term in terms)
        (
          term.name,
          BookFilters(terms: [...terms]..remove(term), values: values),
        ),
      if (this['kind'].isNotEmpty)
        (filterKinds[this['kind']]!, without(['kind'])),
      if (this['format'].isNotEmpty)
        (filterFormats[this['format']]!, without(['format'])),
      if (this['series'].isNotEmpty) ('Not in a series', without(['series'])),
      if (this['language'].isNotEmpty)
        (languageName(this['language']), without(['language'])),
      if (yearFrom.isNotEmpty || yearTo.isNotEmpty)
        (
          yearTo.isEmpty
              ? 'Since $yearFrom'
              : yearFrom.isEmpty
              ? 'Up to $yearTo'
              : yearFrom == yearTo
              ? yearFrom
              : '$yearFrom–$yearTo',
          without(['yearFrom', 'yearTo']),
        ),
      if (least.isNotEmpty || most.isNotEmpty)
        (
          most.isEmpty
              ? '$least pages or more'
              : least.isEmpty
              ? 'Up to $most pages'
              : range(least, most),
          without(['pagesMin', 'pagesMax']),
        ),
      if (this['rating'].isNotEmpty)
        (
          this['rating'] == '5' ? 'Rated 5' : 'Rated ${this['rating']} or more',
          without(['rating']),
        ),
    ];
  }

  /// Whether a downloaded [book] matches, for reading offline: what the app
  /// knows about it. [kind] is its library's and [rating] the reader's own.
  bool matches(Book book, {required String kind, required int rating}) {
    bool within(int? value, String from, String to) =>
        from.isEmpty && to.isEmpty ||
        value != null &&
            value > 0 &&
            (from.isEmpty || value >= int.parse(from)) &&
            (to.isEmpty || value <= int.parse(to));
    final format = this['format'];
    return (this['kind'].isEmpty || this['kind'] == kind) &&
        (format.isEmpty ||
            book.format == format ||
            format == 'comics' && book.comic) &&
        (this['series'].isEmpty || book.seriesId.isEmpty) &&
        (this['language'].isEmpty ||
            '${book.json['language'] ?? ''}-'.toLowerCase().startsWith(
              '${this['language']}-'.toLowerCase(),
            )) &&
        within(book.year, this['yearFrom'], this['yearTo']) &&
        within(book.pageCount, this['pagesMin'], this['pagesMax']) &&
        (this['rating'].isEmpty || rating >= int.parse(this['rating'])) &&
        terms.every(
          (t) => book
              .termsOf(t.role)
              .any((name) => name.toLowerCase() == t.name.toLowerCase()),
        );
  }
}

/// A listing's filters under a name, kept in the reader's account. [series]:
/// it lists series, not books. [pinned]: it has a shelf on the home page.
class SavedFilter {
  const SavedFilter({
    required this.id,
    required this.name,
    required this.query,
    this.series = false,
    this.pinned = false,
  });

  factory SavedFilter.fromJson(Json item) {
    final value = item['value'] as Json;
    return SavedFilter(
      id: item['id'] as String,
      name: value['name'] as String? ?? '',
      query: value['query'] as String? ?? '',
      series: value['series'] == true,
      pinned: value['pinned'] == true,
    );
  }

  final String id;
  final String name;
  final String query;
  final bool series;
  final bool pinned;

  Json get value => {
    'name': name,
    'query': query,
    'series': series,
    'pinned': pinned,
  };
}

/// What a listing's query chooses, as a saved filter or a home shelf keeps it.
class ShelfChoice {
  const ShelfChoice({
    this.filters = const BookFilters(),
    this.status = '',
    this.library,
    this.sort,
    this.search = '',
    this.decade = '',
    this.year,
    this.series,
    this.title,
  });

  factory ShelfChoice.fromQuery(String query, {String? title, bool? series}) {
    final q = Uri(query: query).queryParametersAll;
    String one(String name) => q[name]?.firstOrNull ?? '';
    return ShelfChoice(
      filters: BookFilters.fromQuery(q),
      status: filterStatuses.containsKey(one('status')) ? one('status') : '',
      library: int.tryParse(one('library')),
      sort: one('sort').isEmpty ? null : one('sort'),
      search: one('q'),
      decade: one('decade'),
      year: int.tryParse(one('year')),
      series: series ?? (one('view').isEmpty ? null : one('view') == 'series'),
      title: title,
    );
  }

  final BookFilters filters;
  final String status;
  final int? library;
  final String? sort;
  final String search;
  final String decade;
  final int? year;

  /// Whether it lists series; null leaves it to the library.
  final bool? series;

  /// What the shelf is called: a person's name, a saved filter's.
  final String? title;

  String get query => Uri(
    queryParameters: {
      if (status.isNotEmpty) 'status': status,
      if (library != null) 'library': '$library',
      if (sort != null) 'sort': sort,
      if (search.isNotEmpty) 'q': search,
      if (decade.isNotEmpty) 'decade': decade,
      if (year != null) 'year': '$year',
      ...filters.query,
    },
  ).query;
}
