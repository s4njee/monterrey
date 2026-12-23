// Sending finished volumes to AniList from the app (backlog B12.8).
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monterrey/data/api.dart';
import 'package:monterrey/data/models.dart';
import 'package:monterrey/pages/track_series.dart';
import 'package:monterrey/theme/paper_theme.dart';

Json _tracker([List<Json> series = const []]) => {
  'connectPage': 'https://anilist.co/',
  'name': 'reader-there',
  'refused': false,
  'series': series,
};

Json _naruto({int volumes = 0, int due = 0, String error = ''}) => {
  'seriesId': 's',
  'title': 'NARUTO',
  'volumes': volumes,
  'chapters': 0,
  'sentAt': 0,
  'due': due,
  'error': error,
};

class _Api extends MonterreyApi {
  _Api() : super(Uri.parse('http://127.0.0.1:9'));
  final asked = <String>[];

  @override
  Future<List<Json>> searchTracker(String name) async {
    asked.add('search $name');
    return [
      {'id': 20, 'title': 'NARUTO', 'year': 1999, 'kind': 'MANGA'},
    ];
  }

  @override
  Future<Json> trackSeries(String id, int? media) async {
    asked.add('$id to $media');
    return _tracker([if (media != null) _naruto(due: 1)]);
  }
}

void main() {
  testWidgets('says what is sent, and sends only what was chosen', (
    tester,
  ) async {
    final api = _Api();
    var tracker = _tracker();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildPaperTheme(PaperTheme.day),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showTracker(
                context,
                api,
                tracker,
                id: 's',
                name: 'Naruto',
                onChanged: (now) => tracker = now,
              ),
              child: const Text('Go'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Go'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('the number of the last volume or chapter'),
      findsOneWidget,
    );
    expect(api.asked, isEmpty, reason: 'looking sends the name typed');
    await tester.tap(find.byTooltip('Search'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ListTile, 'NARUTO'));
    await tester.pumpAndSettle();
    expect(api.asked, ['search Naruto', 's to 20']);
    expect(tracks(tracker, 's'), isTrue);

    await tester.tap(find.text('Go'));
    await tester.pumpAndSettle();
    expect(find.textContaining('go to NARUTO on AniList'), findsOneWidget);
    await tester.tap(find.text('Stop sending'));
    await tester.pumpAndSettle();
    expect(api.asked.last, 's to null');
    expect(tracks(tracker, 's'), isFalse);
  });

  test('what was sent', () {
    String day(DateTime at) => 'then';
    expect(sentText(_naruto(), day), 'Nothing finished yet.');
    expect(sentText(_naruto(due: 1), day), 'Sending what you’ve finished…');
    expect(
      sentText(_naruto(volumes: 3), day),
      'AniList has volume 3, since then.',
    );
    expect(sentText(_naruto(volumes: 3, error: 'No.'), day), 'No.');
  });
}
