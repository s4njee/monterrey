import 'package:material_ui/material_ui.dart';

import '../data/models.dart';
import '../data/reading_settings.dart';
import '../theme/paper_theme.dart';
import 'reading_aids.dart';

/// The first and last page of the chapter [position] is in, or of the book.
(int, int) chapterPages(Book book, int position, int pageCount) {
  final chapter = book.chapterAt(position, topLevel: true);
  if (chapter == null) return (1, pageCount);
  final last = chapter.start + chapter.pages - 1;
  return (chapter.start.clamp(1, pageCount), last.clamp(1, pageCount));
}

/// What a screen reader says after a turn, as the web reader does: the page, and
/// how far into the chapter when the page number didn't change (B15.1).
String turnedTo(int page, int total, {double? chapterProgress}) => [
  'Page $page of $total',
  if (chapterProgress != null)
    '${(chapterProgress * 100).round()}% of the chapter',
].join(', ');

abstract interface class ReaderEngine {
  int get pageCount;
  Widget view();
  Future<void> seek(int page);
  Future<void> goTo(Json locator);
  Future<void> jump(Chapter chapter);

  /// Turns the page: a key, a volume button or a scroll wheel (B5.1, B5.2,
  /// B5.4). A comic page larger than the screen is read through first, and a
  /// scrolled book moves on by a screen.
  Future<void> turn(bool forward);

  /// Goes to the first or last page of the chapter [position] is in, or of the
  /// book when it has no chapters.
  Future<void> toChapterEdge(int position, {required bool end});

  /// Whether pages run right to left, so a tap on the left turns forward.
  bool get rtl;

  /// Whether a tap at a side of the page turns it (paged, not scrolling).
  bool get tapTurns;

  /// Whether a scroll wheel turns pages now (B5.4): not where it scrolls the
  /// book, or moves about a page larger than the screen.
  bool get wheelTurns;

  /// Whether the pages scroll on, so they can by themselves (B3.11).
  bool get rolls;

  /// Keeps the pages scrolling at [pace] pixels a second, asked again every
  /// half second; 0 stops them.
  Future<Rolling> roll(double pace);

  /// Whether a page is on its way in or out now, as far as Flutter can tell:
  /// Readium turns its own pages. Work that can wait does (B16.5).
  bool get turning;

  /// Lets go of what can be read again: the device is short of memory (B16.6).
  void freeMemory();

  /// Completes once the first page is on screen.
  Future<void> get shown;

  /// Applies the reading settings; [textScale] is the system text scale, which
  /// sets the text size until the reader picks one.
  Future<void> preferences(
    PaperColors colors,
    ReadingSettings settings,
    double textScale,
  );
  Future<void> close();
}
