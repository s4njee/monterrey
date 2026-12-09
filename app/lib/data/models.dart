typedef Json = Map<String, dynamic>;

class Book {
  Book(this.json);

  final Json json;
  String get id => json['id'] as String;
  String get title => json['title'] as String;
  String get author => (json['authors'] as List? ?? []).join(', ');
  String get format => json['format'] as String;
  bool get comic => format == 'cbz' || format == 'cbr';
  bool get pdf => format == 'pdf';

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

  /// When the status last changed (ms), as sync keeps it.
  int get statusUpdatedAt => state['statusUpdatedAt'] as int? ?? 0;
  int? get year => json['year'] as int?;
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
