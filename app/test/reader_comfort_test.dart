import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monterrey/data/reading_settings.dart';
import 'package:monterrey/reader/reader_brightness.dart';
import 'package:monterrey/reader/reader_clock.dart';
import 'package:monterrey/reader/rotation_lock.dart';

void main() {
  group('brightness (TAB-7)', () {
    test('the top of the slider is the screen, the bottom dims', () {
      expect(screenLevel(1), 1);
      expect(screenLevel(dimBelow), closeTo(0.01, 1e-9));
      expect(screenLevel(0), closeTo(0.01, 1e-9));
      expect(dimming(1), 0);
      expect(dimming(dimBelow), 0);
      expect(dimming(0), maxDimming);
      expect(dimming(dimBelow / 2), closeTo(maxDimming / 2, 1e-9));
    });

    test('the system brightness sits above the dimmed part', () {
      expect(sliderFor(0), dimBelow);
      expect(sliderFor(1), 1);
      expect(brightnessLabel(1), '100%');
      expect(brightnessLabel(dimBelow), '0%');
      expect(brightnessLabel(0.1), 'Dimmed');
    });

    test('Auto is remembered as Paper or Night', () {
      const auto = ReadingSettings();
      expect(auto.pageTheme, PageTheme.auto);
      expect(auto.shownTheme(night: false), PageTheme.paper);
      expect(auto.shownTheme(night: true), PageTheme.night);
      const sepia = ReadingSettings(pageTheme: PageTheme.sepia);
      expect(sepia.shownTheme(night: true), PageTheme.sepia);
    });
  });

  group('rotation lock (TAB-6)', () {
    test('holds the orientation either way up', () {
      expect(HeldOrientation.of(Orientation.portrait).orientations, [
        DeviceOrientation.portraitUp,
        DeviceOrientation.portraitDown,
      ]);
      expect(HeldOrientation.of(Orientation.landscape).orientations, [
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
      expect(HeldOrientation.saved('landscape'), HeldOrientation.landscape);
      expect(HeldOrientation.saved(''), isNull);
      expect(HeldOrientation.saved(null), isNull);
    });

    test('on iOS, waits until the iPad is held the book\'s way', () {
      HeldOrientation? ask(
        HeldOrientation? held,
        Orientation now, {
        bool canLock = true,
        bool iOS = true,
      }) =>
          orientationToAsk(held, now, canLock: canLock, keepsCurrentOnly: iOS);
      const landscape = HeldOrientation.landscape;
      expect(ask(landscape, Orientation.landscape), landscape);
      expect(ask(landscape, Orientation.portrait), isNull);
      // Android turns the screen to the book's orientation itself.
      expect(ask(landscape, Orientation.portrait, iOS: false), landscape);
      // In a window, or with no lock, nothing is asked.
      expect(ask(landscape, Orientation.landscape, canLock: false), isNull);
      expect(ask(null, Orientation.landscape), isNull);
    });

    testWidgets('is asked of the system and let go', (tester) async {
      final calls = <Object?>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'SystemChrome.setPreferredOrientations') {
            calls.add(call.arguments);
          }
          return null;
        },
      );
      await holdOrientation(HeldOrientation.portrait);
      await holdOrientation(null);
      expect(calls, [
        ['DeviceOrientation.portraitUp', 'DeviceOrientation.portraitDown'],
        <String>[],
      ]);
    });

    testWidgets('only with the whole screen', (tester) async {
      addTearDown(tester.view.reset);
      final screen = tester.view.display.size;
      Future<bool> check(Size window) async {
        tester.view.physicalSize = window;
        late bool result;
        await tester.pumpWidget(
          Builder(
            builder: (context) {
              result = fillsScreen(context);
              return const SizedBox();
            },
          ),
        );
        return result;
      }

      expect(await check(screen), isTrue);
      // Turned a quarter: still the whole screen.
      expect(await check(screen.flipped), isTrue);
      // Half the screen, as in Split View.
      expect(
        await check(Size(screen.longestSide / 2, screen.shortestSide)),
        isFalse,
      );
    });
  });

  group('clock (TAB-8)', () {
    testWidgets('shows the time and the battery, on the minute', (
      tester,
    ) async {
      var now = DateTime(2026, 12, 9, 22, 41, 30);
      int? level = 82;
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(alwaysUse24HourFormat: true),
            child: ReaderClock(
              style: const TextStyle(),
              now: () => now,
              battery: () async => level,
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('22:41 · 82%'), findsOneWidget);
      now = DateTime(2026, 12, 9, 22, 42);
      level = null;
      await tester.pump(const Duration(seconds: 30));
      await tester.pump();
      expect(find.text('22:42'), findsOneWidget);
    });
  });
}
