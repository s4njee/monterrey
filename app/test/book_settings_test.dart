import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monterrey/data/api.dart';
import 'package:monterrey/data/local_library.dart';
import 'package:monterrey/data/page_schedule.dart';
import 'package:monterrey/data/reading_settings.dart';
import 'package:monterrey/data/session.dart';
import 'package:monterrey/pages/reading_settings_sheet.dart';
import 'package:monterrey/theme/paper_theme.dart';

/// B3.6: reading settings for one book, over the reader's, kept in step.
void main() {
  late Session session;
  setUp(() {
    HttpOverrides.global = null;
    final local = LocalLibrary(Directory.systemTemp, NativeDatabase.memory());
    session = Session(local);
    addTearDown(local.close);
    addTearDown(session.dispose);
  });

  test('changes stay with the book until they are given up', () async {
    await session.setReading(
      const ReadingSettings(textSize: 5, warmth: 0.2).withSchedule(
        const ThemeSchedule(
          day: (pageTheme: PageTheme.paper, warmth: 0.1),
          night: (pageTheme: PageTheme.paper, warmth: 0.1),
        ),
      ),
    );
    session.readingBook('a', true);
    expect(session.ownReading, isNull);
    await session.keepOwnReading(const ReadingSettings());
    await session.setReadingHere(
      session.readingHere.copyWith(textSize: 8, pageTheme: PageTheme.sepia),
    );
    expect(session.reading.chosenTextSize, 5);
    expect(session.ownReading!.toJson(), {'pageTheme': 'sepia', 'textSize': 8});
    // Its own page colour comes before the schedule's; the warmth doesn't.
    expect(session.readingNow.pageTheme, PageTheme.sepia);
    expect(session.readingNow.warmth, 0.1);
    // The usual size is the reader's, not the device's.
    await session.setReadingHere(session.readingHere.withUsualTextSize());
    expect(session.readingHere.chosenTextSize, 5);
    // The schedule is the reader's.
    await session.setReadingHere(session.readingHere.withSchedule(null));
    expect(session.reading.themeSchedule, isNull);
    expect(session.ownReading!.toJson(), {'pageTheme': 'sepia'});

    // The next book opens before the last closes.
    session.readingBook('b', true);
    session.readingBook('a', false);
    expect(session.ownReading, isNull);
    expect(session.readingNow.pageTheme, PageTheme.auto);
    session.readingBook('a', true);
    await session.keepOwnReading(null);
    expect(session.readingHere, session.reading);
  });

  test('the newest edit wins on the server and here', () async {
    final kept = <String, Map<String, Object?>>{};
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      final body = await utf8.decodeStream(request);
      Object answer = {'settings': <String, Object?>{}, 'version': 2};
      if (request.uri.path.startsWith('/api/me/items')) {
        if (request.method == 'PUT') {
          final json = jsonDecode(body) as Map<String, Object?>;
          final id = request.uri.pathSegments.last;
          answer = kept[id] = {
            'id': id,
            'updatedAt': json['updatedAt'],
            'value': json['deleted'] == true
                ? {'deleted': true}
                : json['value'],
          };
        } else {
          answer = kept.values.toList();
        }
      }
      request.response
        ..headers.contentType = ContentType.json
        ..write(jsonEncode(answer));
      await request.response.close();
    });
    session.api = MonterreyApi(Uri.parse('http://127.0.0.1:${server.port}'));
    session.readingBook('a', true);
    await session.keepOwnReading(const ReadingSettings(textSize: 8));
    await session.syncReading();
    expect(kept['a']!['value'], {'textSize': 8});

    final later = (kept['a']!['updatedAt'] as int) + 10;
    kept['a'] = {
      'id': 'a',
      'updatedAt': later,
      'value': {'font': 'atkinson'},
    };
    await session.syncReading();
    expect(session.ownReading!.toJson(), {'font': 'atkinson'});

    await session.keepOwnReading(null);
    await session.syncReading();
    expect(kept['a']!['value'], {'deleted': true});
    await session.syncReading();
    expect(session.ownReading, isNull);
  });

  testWidgets('the panel switches between the book and the reader', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 4000);
    addTearDown(tester.view.reset);
    session.readingBook('a', true);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildPaperTheme(PaperTheme.day),
        home: Scaffold(
          body: ReadingSettingsSheet(session: session, appNight: false),
        ),
      ),
    );
    Future<void> tap(Finder finder) async {
      await tester.ensureVisible(finder);
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        await tester.tap(finder);
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pumpAndSettle();
    }

    await tap(find.byKey(const ValueKey('book-only')));
    expect(find.text('Reset to your settings'), findsOneWidget);
    await tap(find.text('Scroll'));
    expect(session.reading.isDefault, isTrue);
    expect(session.ownReading!.layout, ReadingLayout.scroll);
    await tap(find.text('Reset to your settings'));
    expect(session.ownReading!.isDefault, isTrue);
    await tap(find.byKey(const ValueKey('book-only')));
    expect(session.ownReading, isNull);
    expect(find.text('Reset to defaults'), findsOneWidget);
  }, variant: const TargetPlatformVariant({TargetPlatform.linux}));
}
