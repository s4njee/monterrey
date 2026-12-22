import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monterrey/data/page_schedule.dart';
import 'package:monterrey/data/reading_defaults.g.dart';
import 'package:monterrey/data/reading_settings.dart';
import 'package:monterrey/pages/page_colour_controls.dart';
import 'package:monterrey/theme/paper_theme.dart';

/// Page colours of your own and by time of day (B3.8). The sun cases are
/// shared with the web (web/src/reader/pageSchedule.test.ts).
void main() {
  final spec = jsonDecode(
    File('../design/reading-settings.json').readAsStringSync(),
  ) as Map<String, dynamic>;

  group('sunrise and sunset', () {
    final sun = spec['sunCases'] as Map<String, dynamic>;
    final tolerance = Duration(minutes: sun['toleranceMinutes'] as int);
    for (final c in (sun['cases'] as List).cast<Map<String, dynamic>>()) {
      test('at ${c['lat']}, ${c['lon']} on ${c['date']}', () {
        final [y, m, d] = (c['date'] as String)
            .split('-')
            .map(int.parse)
            .toList();
        for (final (rising, want) in [(true, c['rise']), (false, c['set'])]) {
          final got = sunEvent(
            (c['lat'] as num).toDouble(),
            (c['lon'] as num).toDouble(),
            y,
            m,
            d,
            rising: rising,
          );
          if (want == null) {
            expect((got as SunAllDay).up, c['up']);
          } else {
            final at = (got as SunAt).at;
            expect(
              at.difference(DateTime.parse(want as String)).abs(),
              lessThan(tolerance),
            );
          }
        }
      });
    }
  });

  const day = (pageTheme: PageTheme.paper, warmth: 0.0);
  const night = (pageTheme: PageTheme.night, warmth: 0.3);

  test('set local times, across midnight too', () {
    const times = ThemeSchedule(day: day, night: night);
    DateTime at(int h, [int m = 0]) => DateTime(2026, 12, 21, h, m);
    expect(times.isNight(at(6, 59)), isTrue);
    expect(times.isNight(at(7)), isFalse);
    expect(times.isNight(at(20, 59)), isFalse);
    expect(times.isNight(at(21)), isTrue);
    expect(times.nextChange(at(12)), at(21));
    expect(times.nextChange(at(22)), DateTime(2026, 12, 22, 7));
    const shift = ThemeSchedule(
      day: day,
      night: night,
      dayAt: '22:00',
      nightAt: '06:00',
    );
    expect(shift.isNight(at(23)), isFalse);
    expect(shift.isNight(at(12)), isTrue);
  });

  test('sunrise and sunset for the place, whatever the time zone', () {
    const sydney = ThemeSchedule(
      mode: ScheduleMode.sunset,
      day: day,
      night: night,
      place: (name: 'Sydney', lat: -33.87, lon: 151.21),
    );
    expect(sydney.isNight(DateTime.parse('2026-12-20T18:30Z')), isTrue);
    expect(sydney.isNight(DateTime.parse('2026-12-20T19:00Z')), isFalse);
    expect(sydney.isNight(DateTime.parse('2026-12-21T09:30Z')), isTrue);
    expect(
      sydney
          .nextChange(DateTime.parse('2026-12-21T02:00Z'))!
          .difference(DateTime.parse('2026-12-21T09:05Z'))
          .abs(),
      lessThan(const Duration(minutes: 4)),
    );
    final tromso = sydney.copyWith(
      place: (name: 'Tromsø', lat: 69.65, lon: 18.96),
    );
    expect(tromso.isNight(DateTime.parse('2026-12-21T12:00Z')), isTrue);
    expect(tromso.isNight(DateTime.parse('2026-06-21T00:00Z')), isFalse);
    expect(tromso.nextChange(DateTime.parse('2026-12-21T12:00Z')), isNull);
  });

  test('the schedule sets the page colour and warmth in effect', () {
    final chosen = const ReadingSettings(
      pageTheme: PageTheme.sepia,
      warmth: 0.1,
    ).withSchedule(const ThemeSchedule(day: day, night: night));
    final late = chosen.inEffect(DateTime(2026, 12, 21, 23));
    expect((late.pageTheme, late.warmth), (PageTheme.night, 0.3));
    final noon = chosen.inEffect(DateTime(2026, 12, 21, 12));
    expect((noon.pageTheme, noon.warmth), (PageTheme.paper, 0.0));
    expect(chosen.withSchedule(null).themeSchedule, isNull);
    expect(chosen.withSchedule(null).pageTheme, PageTheme.sepia);
  });

  test('custom colours make the palette, dark when the page is', () {
    const own = PageColors(Color(0xFF203040), Color(0xFFF0E0C0));
    final s = const ReadingSettings(pageTheme: PageTheme.custom)
        .copyWith(pageColors: own);
    expect(s.palette(night: false).bg, own.bg);
    expect(s.palette(night: false).ink, own.ink);
    expect(s.isDark(night: false), isTrue);
    expect(
      const ReadingSettings(pageTheme: PageTheme.custom)
          .palette(night: true)
          .bg,
      colorOf(ReadingDefaults.customBg),
    );
  });

  test('the controls stay legible on hard-to-read custom colours', () {
    const poor = PageColors(Color(0xFF203040), Color(0xFF405060));
    final s = const ReadingSettings(pageTheme: PageTheme.custom)
        .copyWith(pageColors: poor);
    // The page keeps the reader's colours; the controls don't.
    expect(s.palette(night: false).ink, poor.ink);
    final chrome = s.palette(night: false, chrome: true);
    expect(chrome.bg, poor.bg);
    expect(contrastOf(chrome.ink, chrome.bg), greaterThan(4.5));
  });

  test('contrast warns below 4.5:1, as on the web', () {
    const white = Color(0xFFFFFFFF);
    expect(const PageColors(white, Color(0xFF777777)).low, isTrue);
    expect(const PageColors(white, Color(0xFF767676)).low, isFalse);
  });

  test('round-trips through JSON and drops what the server refuses', () {
    final schedule = {
      'mode': 'sunset',
      'day': {'pageTheme': 'custom', 'warmth': 0},
      'night': {'pageTheme': 'night', 'warmth': 0.4},
      'dayAt': '07:00',
      'nightAt': '21:30',
      'place': {'name': 'Oslo', 'lat': 59.91, 'lon': 10.75},
    };
    final json = {
      'pageTheme': 'custom',
      'pageColors': {'bg': '#203040', 'ink': '#f0e0c0'},
      'themeSchedule': schedule,
    };
    final s = ReadingSettings.fromJson(json, version: 2);
    expect(s.pageTheme, PageTheme.custom);
    expect(jsonDecode(jsonEncode(s.toJson())), {
      'pageTheme': 'custom',
      'pageColors': {'bg': '#203040', 'ink': '#F0E0C0'},
      'themeSchedule': schedule,
    });
    for (final bad in <Map<String, Object?>>[
      {...schedule, 'mode': 'moon'},
      {...schedule, 'place': null},
      {...schedule, 'dayAt': '7:00'},
      {
        ...schedule,
        'day': {'pageTheme': 'auto', 'warmth': 0},
      },
      {
        ...schedule,
        'place': {'name': 'Pole', 'lat': 91, 'lon': 0},
      },
    ]) {
      expect(
        ReadingSettings.fromJson({'themeSchedule': bad}, version: 2).toJson(),
        isEmpty,
      );
    }
  });

  Widget sheet(Widget child) => MaterialApp(
    theme: buildPaperTheme(PaperTheme.day),
    home: Scaffold(body: SingleChildScrollView(child: child)),
  );

  testWidgets('custom colours warn when the text is hard to read', (
    tester,
  ) async {
    var colors = const PageColors(Color(0xFFFFFFFF), Color(0xFF111111));
    await tester.pumpWidget(
      StatefulBuilder(
        builder: (context, setState) => sheet(
          CustomColours(
            colors: colors,
            onChanged: (c) => setState(() => colors = c),
          ),
        ),
      ),
    );
    expect(find.textContaining('hard to read'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('custom-target-text')));
    await tester.pump();
    await tester.enterText(find.byKey(const ValueKey('custom-hex')), '#AAAAAA');
    await tester.pump();
    expect(colors.ink, const Color(0xFFAAAAAA));
    expect(colors.bg, const Color(0xFFFFFFFF));
    expect(find.textContaining('hard to read'), findsOneWidget);
  });

  testWidgets('the schedule turns on, picks sunset and a place', (
    tester,
  ) async {
    ThemeSchedule? schedule;
    await tester.pumpWidget(
      StatefulBuilder(
        builder: (context, setState) => sheet(
          ThemeScheduleControls(
            schedule: schedule,
            now: DateTime(2026, 12, 21, 12),
            onChanged: (s) => setState(() => schedule = s),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('schedule')));
    await tester.pumpAndSettle();
    expect(schedule?.mode, ScheduleMode.times);
    expect(
      find.textContaining(RegExp(r'^Day now · night from (21:00|9:00 PM)$')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('schedule-sunset')));
    await tester.pumpAndSettle();
    expect(schedule?.place?.name, 'London');
    await tester.tap(find.byKey(const ValueKey('place')));
    await tester.pumpAndSettle();
    // The last of the list, past the cities.
    await tester.dragUntilVisible(
      find.text('Somewhere else…'),
      find.byType(Scrollable).last,
      const Offset(0, -400),
    );
    await tester.tap(find.text('Somewhere else…').last);
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('latitude')), '-41.29');
    await tester.enterText(find.byKey(const ValueKey('longitude')), '174.78');
    await tester.pump();
    expect(schedule?.place, (name: '-41.29, 174.78', lat: -41.29, lon: 174.78));
    await tester.tap(find.byKey(const ValueKey('schedule')));
    await tester.pumpAndSettle();
    expect(schedule, isNull);
  });
}
