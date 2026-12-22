import 'package:flutter_test/flutter_test.dart';
import 'package:monterrey/data/models.dart';
import 'package:monterrey/reader/comic_engine.dart';

void main() {
  test('a comic lists who made it, people first (B8.13)', () {
    final book = Book({
      'id': 'c',
      'title': 'Criminal',
      'format': 'cbz',
      'publisher': 'Marvel',
      'credits': {
        'writers': ['Ed Brubaker'],
        'pencillers': ['Sean Phillips'],
        'inkers': ['Sean Phillips'],
        'editors': ['A', 'B'],
        'imprint': 'Icon',
        'characters': ['Jack'],
        'ageRating': 'Mature 17+',
      },
    });
    // Each with the role its names lead to other books by (B10.5).
    expect(
      [for (final (label, names, role) in book.credits) '$label: $names $role'],
      [
        'Writer: [Ed Brubaker] author',
        'Art: [Sean Phillips] artist',
        'Editors: [A, B] crew',
        'Publisher: [Marvel] publisher',
        'Imprint: [Icon] null',
        'Characters: [Jack] character',
        'Age rating: [Mature 17+] null',
      ],
    );
    // A novel's publisher has its own place; credits are for comics.
    expect(
      Book({
        'id': 'n',
        'title': 'Emma',
        'format': 'epub',
        'publisher': 'Penguin',
      }).credits,
      isEmpty,
    );
  });

  test('a direction chosen for one volume covers its series (B8.5)', () {
    final volume = Book({
      'id': 'v2',
      'title': 'Yotsuba 2',
      'format': 'cbz',
      'series': 'Yotsuba&! ',
      'libraryId': 3,
    });
    expect(comicSeriesKey(volume), 'comic.series.3.yotsuba&!');
    expect(
      comicSeriesKey(Book({'id': 'x', 'title': 'One-shot', 'format': 'cbz'})),
      isNull,
    );
    // Its own choice, else the series', else what the book says.
    expect(comicDirection('ltr', 'rtl'), ComicDirection.ltr);
    expect(comicDirection('publication', 'rtl'), ComicDirection.rtl);
    expect(comicDirection(null, 'rtl'), ComicDirection.rtl);
    expect(comicDirection(null, ''), ComicDirection.publication);
    expect(comicDirection(null, null), ComicDirection.publication);
  });

  test('a volume not yet opened takes its series\' layout and fit (B8.1)', () {
    expect(comicOpening(seriesPages: 'spread', seriesFit: 'width'), (
      ComicLayout.spread,
      ComicFit.width,
    ));
    expect(
      comicOpening(
        pages: 'single',
        fit: 'height',
        seriesPages: 'spread',
        seriesFit: 'width',
      ),
      (ComicLayout.single, ComicFit.height),
    );
    // A layout kept under the old name counts as the volume's own.
    expect(
      comicOpening(legacy: 'single', seriesPages: 'spread').$1,
      ComicLayout.saved(null, 'single'),
    );
    expect(comicOpening(), (ComicLayout.auto, ComicFit.page));
  });
}
