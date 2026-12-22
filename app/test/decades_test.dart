import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monterrey/data/decades.dart';
import 'package:monterrey/data/models.dart';
import 'package:monterrey/theme/paper_theme.dart';
import 'package:monterrey/ui/decade_row.dart';

Book comic(String series, double number, [int? year, int? month]) => Book({
  'id': '$series$number',
  'title': '$series #$number',
  'format': 'cbz',
  'series': series,
  'seriesIndex': number,
  'year': ?year,
  'month': ?month,
});

void main() {
  final books = [
    comic('Thor', 126, 1966, 3),
    comic('Avengers', 26, 1966, 3),
    comic('Avengers', 3, 1964, 1),
    comic('Avengers', 125, 1974, 7),
    comic('Watchmen', 1),
    Book({'id': 'n', 'title': 'Emma', 'format': 'epub', 'year': 1965}),
  ];

  test('downloaded comics are counted as the server counts them', () {
    final decades = Decades.of(books);
    expect(decades.counts, [(1960, 3), (1970, 1)]);
    expect(decades.undated, 1);
    expect(
      Decades.fromJson({
        'decades': [
          {'decade': 1960, 'count': 3},
        ],
        'undated': 2,
      }).counts,
      [(1960, 3)],
    );
    List<String> ids(DecadeChoice choice) => [
      for (final b in books)
        if (inDecade(b, choice)) b.id,
    ];
    expect(ids((decade: '1960', year: null)), hasLength(3));
    expect(ids((decade: '1960', year: 1964)), ['Avengers3.0']);
    expect(ids((decade: 'undated', year: null)), ['Watchmen1.0']);
    expect(ids(everyDecade), hasLength(6));
    expect(isDecade('1965'), isFalse);
    expect(isDecade('undated'), isTrue);
  });

  test('comics sort as published, or by series', () {
    final sixties = books.where((b) => b.year != null && b.comic).toList();
    expect(
      [for (final b in sixties..sort(byCoverDate)) b.id],
      ['Avengers3.0', 'Avengers26.0', 'Thor126.0', 'Avengers125.0'],
    );
    expect(
      [for (final b in sixties..sort(bySeries)) b.id],
      ['Avengers3.0', 'Avengers26.0', 'Avengers125.0', 'Thor126.0'],
    );
    expect(seriesRows(sixties, 2), [
      (heading: 'Avengers', start: 0, count: 0),
      (heading: null, start: 0, count: 2),
      (heading: null, start: 2, count: 1),
      (heading: 'Thor', start: 3, count: 0),
      (heading: null, start: 3, count: 1),
    ]);
  });

  testWidgets('the row picks a decade, a year and an order', (tester) async {
    var choice = everyDecade;
    var grouped = false;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildPaperTheme(PaperTheme.day),
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => DecadeRow(
              decades: const Decades([(1960, 1), (1990, 9012)], 3),
              choice: choice,
              onChoose: (next) => setState(() => choice = next),
              bySeries: grouped,
              onBySeries: (next) => setState(() => grouped = next),
            ),
          ),
        ),
      ),
    );
    expect(find.text('All years'), findsNothing);
    expect(find.bySemanticsLabel('1990s, 9,012 comics'), findsOneWidget);
    expect(find.bySemanticsLabel('1960s, 1 comic'), findsOneWidget);
    await tester.tap(find.textContaining('9,012'));
    await tester.pump();
    expect(choice, (decade: '1990', year: null));
    await tester.tap(find.text('1991'));
    await tester.pump();
    expect(choice, (decade: '1990', year: 1991));
    await tester.tap(find.text('By series'));
    expect(grouped, isTrue);
    await tester.tap(find.textContaining('Undated'));
    await tester.pump();
    expect(choice, (decade: 'undated', year: null));
    expect(find.text('All years'), findsNothing);
  });
}
