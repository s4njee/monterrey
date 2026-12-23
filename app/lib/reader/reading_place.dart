import '../data/models.dart';

/// What the reader's footer says about the place in the book (B4.5): the
/// pages left, the time left in the chapter or the book, the percentage, or
/// nothing. The web reader has the same rules (web/src/reader/readingPlace.ts);
/// their cases are in design/reading-tools.json.
enum FooterChoice {
  pages,
  chapter,
  book,
  percent,
  none;

  static FooterChoice? byName(String? name) => values.asNameMap()[name];
}

class ReadingPlace {
  ReadingPlace(this.book, this.wordsPerMinute, {int? pageCount})
    : pageCount = pageCount ?? book.pageCount;

  final Book book;
  final double wordsPerMinute;
  final int pageCount;

  int? _minutes(int pages) =>
      book.countsPages || book.wordCount <= 0 || pageCount <= 0
      ? null
      : (pages * book.wordCount / pageCount / wordsPerMinute).ceil();

  /// What a tap goes through on [page], in order.
  List<FooterChoice> offered(int page) => [
    for (final choice in FooterChoice.values)
      if (switch (choice) {
        FooterChoice.chapter =>
          book.chapterMinutes(page, wordsPerMinute) != null,
        FooterChoice.book => _minutes(1) != null,
        _ => true,
      })
        choice,
  ];

  /// [choice], or what stands in for it here: without one, the time left in
  /// the chapter, or the pages left in books that count pages.
  FooterChoice shown(int page, FooterChoice? choice) {
    final wanted =
        choice ??
        (book.countsPages ? FooterChoice.pages : FooterChoice.chapter);
    return offered(page).contains(wanted) ? wanted : FooterChoice.pages;
  }

  FooterChoice next(int page, FooterChoice? choice) {
    final all = offered(page);
    return all[(all.indexOf(shown(page, choice)) + 1) % all.length];
  }

  String text(int page, double progress, FooterChoice? choice) {
    final left = (pageCount - page).clamp(0, pageCount);
    return switch (shown(page, choice)) {
      FooterChoice.chapter =>
        '${timeLabel(book.chapterMinutes(page, wordsPerMinute)!)} left in chapter',
      FooterChoice.book => '${timeLabel(_minutes(left + 1)!)} left in book',
      FooterChoice.percent => '${(progress.clamp(0, 1) * 100).round()}%',
      FooterChoice.none => '',
      FooterChoice.pages => left == 1 ? '1 page left' : '$left pages left',
    };
  }

  /// How long a chapter of [pages] is in Contents (B4.4): its time to read,
  /// or its pages where there is no such time. Empty when it shares its page
  /// with the next.
  String chapterLength(int pages) {
    if (pages <= 0) return '';
    final minutes = _minutes(pages);
    if (minutes != null) return timeLabel(minutes);
    return pages == 1 ? '1 p.' : '$pages pp.';
  }
}

/// "2 h 10 min".
String timeLabel(int minutes) {
  final hours = minutes ~/ 60;
  final rest = minutes % 60;
  return [
    if (hours > 0) '$hours h',
    if (rest > 0 || hours == 0) '$rest min',
  ].join(' ');
}
