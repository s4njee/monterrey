typedef Json = Map<String, dynamic>;

class Book {
  Book(this.json);

  final Json json;
  String get id => json['id'] as String;
  String get title => json['title'] as String;
  String get author => (json['authors'] as List? ?? []).join(', ');
  String get format => json['format'] as String;

  /// A tag like en-GB, when the file says it.
  String? get language => switch (json['language']) {
    final String tag when tag.isNotEmpty => tag,
    _ => null,
  };

  /// CBZ, CBR, CB7, CBT or a folder of images (B8.6): all arrive as CBZ.
  bool get comic =>
      const {'cbz', 'cbr', 'cb7', 'cbt', 'images'}.contains(format);
  bool get pdf => format == 'pdf';

  String get publisher => json['publisher'] as String? ?? '';

  /// Who made a comic and what it's about, as label, names and the role each
  /// name can be looked up by, null for none (B8.13, B10.5): the
  /// people first, then the publisher, then story arcs, characters and tags.
  /// An artist who both pencils and inks shows once, as Art.
  List<(String, List<String>, String?)> get credits {
    if (!comic) return const [];
    final c = json['credits'] as Json? ?? const {};
    List<String> list(String key) => (c[key] as List? ?? []).cast<String>();
    final pencils = list('pencillers');
    final inks = list('inkers');
    final sameArt =
        pencils.isNotEmpty &&
        pencils.length == inks.length &&
        Iterable.generate(pencils.length).every((i) => pencils[i] == inks[i]);
    final rows = <(String, List<String>, String?)>[];
    for (final (key, one, many) in const [
      ('writers', 'Writer', 'Writers'),
      ('pencillers', 'Pencils', 'Pencils'),
      ('inkers', 'Inks', 'Inks'),
      ('colorists', 'Colors', 'Colors'),
      ('letterers', 'Letters', 'Letters'),
      ('coverArtists', 'Cover', 'Cover'),
      ('editors', 'Editor', 'Editors'),
      ('translators', 'Translator', 'Translators'),
    ]) {
      if (sameArt && key == 'inkers') continue;
      final names = list(key);
      if (names.isEmpty) continue;
      final label = sameArt && key == 'pencillers'
          ? 'Art'
          : names.length > 1
          ? many
          : one;
      final role = switch (key) {
        'writers' => 'author',
        'editors' || 'translators' => 'crew',
        _ => 'artist',
      };
      rows.add((label, names, role));
    }
    final imprint = c['imprint'] as String? ?? '';
    if (publisher.isNotEmpty) {
      rows.add(('Publisher', [publisher], 'publisher'));
    }
    if (imprint.isNotEmpty && imprint != publisher) {
      rows.add(('Imprint', [imprint], null));
    }
    for (final (key, label, role) in const [
      ('storyArcs', 'Story arc', 'arc'),
      ('characters', 'Characters', 'character'),
      ('teams', 'Teams', 'team'),
      ('locations', 'Places', null),
      ('genres', 'Genre', 'genre'),
      ('tags', 'Tags', 'tag'),
    ]) {
      final names = list(key);
      if (names.isNotEmpty) rows.add((label, names, role));
    }
    final rating = c['ageRating'] as String? ?? '';
    if (rating.isNotEmpty) rows.add(('Age rating', [rating], null));
    return rows;
  }

  /// The server library the book is in; 0 when unknown (an older download).
  int get libraryId => (json['libraryId'] as num?)?.toInt() ?? 0;

  /// Read a page at a time with no word count (comics and PDFs): readers
  /// show pages left rather than minutes.
  bool get paged => format != 'epub';

  /// A fixed-layout EPUB (picture books, cookbooks, some manga): pages at the
  /// publisher's size, with no type settings (backlog F1.2).
  bool get fixed => json['layout'] == 'fixed';

  /// A PDF's printed page numbers, one per page, when they aren't 1, 2, 3
  /// (PR-5); empty otherwise.
  List<String> get pageLabels =>
      (json['pageLabels'] as List? ?? []).cast<String>();

  /// Shows pages left rather than minutes: comics, PDFs and fixed layouts.
  bool get countsPages => paged || fixed;
  bool get rtl => json['readingDirection'] == 'rtl';
  String get subtitle => json['subtitle'] as String? ?? '';
  String get series => json['series'] as String? ?? '';
  double? get seriesIndex => (json['seriesIndex'] as num?)?.toDouble();

  /// The series' record on the server (B10.1), '' when it has none.
  String get seriesId => json['seriesId'] as String? ?? '';
  double? get volume => (json['volume'] as num?)?.toDouble();
  double? get chapter => (json['chapter'] as num?)?.toDouble();

  /// An annual, one-shot or extra, listed apart.
  bool get special => json['special'] == true;

  /// The names [role] filters this book by (B10.5), from its details: 'person'
  /// is anyone who made it.
  List<String> termsOf(String role) {
    final authors = (json['authors'] as List? ?? []).cast<String>();
    final c = json['credits'] as Json? ?? const {};
    List<String> of(List<String> keys) => [
      for (final key in keys) ...(c[key] as List? ?? []).cast<String>(),
    ];
    const artists = [
      'pencillers',
      'inkers',
      'colorists',
      'letterers',
      'coverArtists',
    ];
    const crew = ['editors', 'translators'];
    return switch (role) {
      // A comic's authors are its writers and pencillers; those are artists.
      'author' => {
        ...of(['writers']),
        ...authors.where((name) => !of(['pencillers']).contains(name)),
      }.toList(),
      'artist' => of(artists),
      'crew' => of(crew),
      'person' => {
        ...authors,
        ...of(['writers', ...artists, ...crew]),
      }.toList(),
      'genre' => of(['genres']),
      'tag' => of(['tags']),
      'publisher' => [if (publisher.isNotEmpty) publisher],
      'character' => of(['characters']),
      'team' => of(['teams']),
      'arc' => of(['storyArcs']),
      _ => const [],
    };
  }

  /// When the status last changed (ms), as sync keeps it.
  int get statusUpdatedAt => state['statusUpdatedAt'] as int? ?? 0;
  int? get year => json['year'] as int?;

  /// A comic's cover month (1–12), when its date has one.
  int? get month => json['month'] as int?;
  int get pageCount => json['pageCount'] as int? ?? 0;
  Json get state => json['state'] as Json? ?? {};
  Json? get locator => state['locator'] as Json?;
  int get opened => state['lastOpenedAt'] as int? ?? 0;
  String get status => state['status'] as String? ?? '';
  double get progress =>
      ((state['totalProgression'] as num?) ?? 0).clamp(0, 1).toDouble();
  String? cover({bool large = false}) =>
      (json['cover'] as Json?)?[large ? 'medium' : 'small'] as String?;
  String get description => json['description'] as String? ?? '';
  int get highlights => json['highlights'] as int? ?? 0;
  int get wordCount => json['wordCount'] as int? ?? 0;
  List<BookTextMatch> get textMatches => (json['textMatches'] as List? ?? [])
      .whereType<Json>()
      .map(BookTextMatch.new)
      .toList();

  /// Minutes to finish at [wordsPerMinute] (the session's learned speed).
  int minutesLeft([double wordsPerMinute = 250]) =>
      (wordCount * (1 - progress) / wordsPerMinute).ceil();

  /// Pages still to read (comics and PDFs show this instead of a time).
  int get pagesLeft =>
      (pageCount - (locatorPosition(locator) ?? (progress * pageCount).round()))
          .clamp(0, pageCount);

  /// Words per Readium position, for reading-speed samples.
  double get wordsPerPosition => pageCount <= 0 ? 0 : wordCount / pageCount;
  int get size => file['size'] as int? ?? 0;
  Json get file => json['file'] as Json? ?? {};
  List<Chapter> get contents =>
      (json['contents'] as List? ?? []).cast<Json>().map(Chapter.new).toList();
  List<Json> get positions =>
      (json['localPositions'] as List? ?? []).cast<Json>();
  List<ComicPage> get comicPages => (json['localComicPages'] as List? ?? [])
      .cast<Json>()
      .map(ComicPage.new)
      .toList();

  Book withState(Json change) => Book({
    ...json,
    'state': {...state, ...change},
  });

  /// The contents entry the reader is in: the deepest (a section within a
  /// chapter), or with [topLevel] the chapter itself.
  Chapter? chapterAt(int position, {bool topLevel = false}) {
    Chapter? current;
    for (final chapter in contents.where(
      (chapter) => chapter.pages > 0 && (!topLevel || chapter.level == 0),
    )) {
      if (chapter.start <= position &&
          (current == null || chapter.start >= current.start)) {
        current = chapter;
      }
    }
    return current;
  }

  /// Minutes to the end of the chapter (not the section within it).
  int? chapterMinutes(int position, [double wordsPerMinute = 250]) {
    final chapter = chapterAt(position, topLevel: true);
    if (chapter == null || countsPages || wordCount <= 0 || pageCount <= 0) {
      return null;
    }
    final remaining = (chapter.start + chapter.pages - position).clamp(
      0,
      chapter.pages,
    );
    return (remaining * wordCount / pageCount / wordsPerMinute).ceil();
  }
}

/// A library the reader can see, from `GET /api/libraries`.
class LibrarySummary {
  const LibrarySummary({
    required this.id,
    required this.name,
    this.books = 0,
    this.kind = 'books',
    this.onHome = true,
    this.cover,
  });

  LibrarySummary.fromJson(Json json)
    : id = (json['id'] as num).toInt(),
      name = json['name'] as String? ?? '',
      books = (json['books'] as num?)?.toInt() ?? 0,
      kind = json['kind'] as String? ?? 'books',
      onHome = json['onHome'] != false,
      cover = (json['cover'] as Json?)?['small'] as String?;

  final int id;
  final String name;
  final int books;
  final String kind;

  /// Its books are on the home page's shelves.
  final bool onHome;

  /// The path of the library's own cover, if an admin gave it one.
  final String? cover;

  Json toJson() => {
    'id': id,
    'name': name,
    'books': books,
    'kind': kind,
    if (!onHome) 'onHome': false,
    if (cover != null) 'cover': {'small': cover},
  };
}

/// The Library screen picks a library only when there is a choice to make:
/// more than one library, or a saved choice the reader can no longer see.
bool showLibraryPicker(List<LibrarySummary> libraries, int? selected) =>
    libraries.length > 1 ||
    (selected != null && !libraries.any((l) => l.id == selected));

class BookTextMatch {
  const BookTextMatch(this.json);
  final Json json;
  Json get snippet => json['snippet'] as Json? ?? {};
  String get before => snippet['before'] as String? ?? '';
  String get highlight => snippet['highlight'] as String? ?? '';
  String get after => snippet['after'] as String? ?? '';
  Json get locator => json['locator'] as Json? ?? {};
}

class Chapter {
  const Chapter(this.json);
  final Json json;
  String get title => json['title'] as String;
  String get href => json['href'] as String;
  int get level => json['level'] as int? ?? 0;
  int get start => json['startPosition'] as int? ?? 0;
  int get pages => json['pages'] as int? ?? 0;
}

class ComicPage {
  const ComicPage(this.json);
  final Json json;
  int get index => json['index'] as int;
  String get href => json['href'] as String? ?? 'page-${index + 1}';
  bool get spread => json['spread'] == true;

  /// What to say when the page can't be drawn: its format, when it's one only
  /// some readers show (B8.14).
  String get failure => switch (href.split('.').last.toLowerCase()) {
    'jxl' => "This page is JPEG XL, a format the app can't show yet.",
    'heic' || 'heif' => "This page is HEIC, a format the app can't show yet.",
    'tif' || 'tiff' => "This page is TIFF, a format the app can't show yet.",
    _ => 'This page could not be decoded.',
  };

  double get aspectRatio {
    final width = json['width'] as int? ?? 0;
    final height = json['height'] as int? ?? 0;
    return width > 0 && height > 0 ? width / height : 1 / 1.45;
  }
}

int? locatorPosition(Json? locator) =>
    (locator?['locations'] as Json?)?['position'] as int?;

String durationLabel(int minutes) {
  if (minutes < 60) return '${minutes}m';
  final hours = minutes ~/ 60;
  final rest = minutes % 60;
  return rest == 0 ? '${hours}h' : '${hours}h ${rest}m';
}

String sizeLabel(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB';
}
