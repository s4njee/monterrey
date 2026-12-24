import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monterrey/reader/device_voice.dart';
import 'package:monterrey/reader/pdf_aloud.dart';
import 'package:monterrey/reader/read_aloud.dart';
import 'package:monterrey/reader/read_aloud_bar.dart';
import 'package:monterrey/reader/read_aloud_rules.dart';
import 'package:monterrey/theme/paper_theme.dart';

final _shared = jsonDecode(
  File('../design/read-aloud.json').readAsStringSync(),
) as Map<String, dynamic>;
List<Map<String, dynamic>> _cases(String name) =>
    (_shared[name] as List).cast<Map<String, dynamic>>();

final _voices = [
  for (final voice in _cases('voices'))
    BookVoice(
      id: voice['id'] as String,
      name: voice['name'] as String,
      language: voice['language'] as String,
      network: voice['network'] as bool,
    ),
];

/// Says a sentence when it's told to.
class _Mouth implements DeviceVoice {
  _Mouth([this.all]);

  final List<BookVoice>? all;
  final said = <(String, String?, double)>[];
  final shown = <bool>[];
  bool ended = false;
  late void Function(String) press;
  Completer<bool>? _saying;

  @override
  Future<List<BookVoice>> voices() async => all ?? _voices;

  @override
  Future<void> begin(String title, String author, void Function(String) c) =>
      Future.sync(() => press = c);

  @override
  Future<bool> speak(String text, {String? voice, double speed = 1}) {
    said.add((text, voice, speed));
    return (_saying = Completer()).future;
  }

  @override
  Future<bool> play(Sound sound, {double speed = 1}) =>
      speak('${sound.path} ${sound.begin}-${sound.end}', speed: speed);

  void _over(bool done) {
    final now = _saying;
    _saying = null;
    now?.complete(done);
  }

  Future<void> finish() {
    _over(true);
    return pumpEventQueue();
  }

  @override
  Future<void> stop() async => _over(false);

  @override
  Future<void> playing(bool playing) async => shown.add(playing);

  @override
  Future<void> end() async => ended = true;
}

class _Recorded extends SentenceSource<int> {
  @override
  bool get narrated => true;
  @override
  Future<int?> first() async => 0;
  @override
  Future<int?> after(int said) async => said < 1 ? said + 1 : null;
  @override
  Future<int?> before(int said) async => null;
  @override
  String words(int said) => '';
  @override
  Future<Sound> recording(int said) async =>
      (path: 'a.mp3', begin: said.toDouble(), end: said + 1.0);
  @override
  Future<void> show(int? said) async {}
  @override
  Future<Object?> chapter(int said) async => 0;
}

void main() {
  test('the choices are the web’s', () {
    expect(aloudSpeeds, _shared['speeds']);
    expect(aloudTimers, _shared['timers']);
    expect(maxSentence, _shared['maxSentence']);
  });

  for (final one in _cases('sentences')) {
    test('sentences: ${one['name']}', () {
      final text = one['text'] as String;
      expect([
        for (final (start, end) in sentencesOf(text))
          text.substring(start, end),
      ], one['sentences']);
    });
  }

  test('a very long sentence is said in parts, with nothing lost', () {
    final text = '${'word word, ' * 120}end.';
    final parts = [
      for (final (start, end) in sentencesOf(text)) text.substring(start, end),
    ];
    expect(parts.every((part) => part.length <= maxSentence), isTrue);
    expect(parts.join(' '), text);
  });

  for (final one in _cases('speakable')) {
    test('speakable: ${one['name']}', () {
      expect(speakable(one['text'] as String), one['speak']);
    });
  }

  for (final one in _cases('offered')) {
    test('offers: ${one['name']}', () {
      expect([
        for (final voice in offeredVoices(_voices, one['language'] as String?))
          voice.id,
      ], one['offered']);
    });
  }

  for (final one in _cases('chosen')) {
    test('chooses: ${one['name']}', () {
      expect(
        chosenVoice(
          _voices,
          one['language'] as String?,
          one['saved'] as String?,
          one['device'] as String?,
        )?.id,
        one['voice'],
      );
    });
  }

  test('a PDF’s sentences know where they are in the page’s text', () {
    const value = 'The lamp was\nlit. The light-\nhouse stood.';
    final said = pdfSentences(value, 3);
    expect(
      [for (final one in said) one.text],
      ['The lamp was lit.', 'The lighthouse stood.'],
    );
    expect(value.substring(said[0].start!, said[0].end), 'The lamp was\nlit.');
    expect(
      value.substring(said[1].start!, said[1].end),
      'The light-\nhouse stood.',
    );
  });

  group('reading', () {
    late _Mouth mouth;
    late List<PdfSentence?> marked;
    late String kept;

    SentenceAloud<PdfSentence> aloud({
      List<String> pages = const ['One. Two.', '', 'Three. Four.'],
      List<BookVoice>? voices,
      String? saved,
    }) {
      mouth = _Mouth(voices);
      marked = [];
      return SentenceAloud(
        source: PdfSentences(
          total: pages.length,
          here: () => 1,
          text: (page) async => pages[page - 1],
          shown: (said) async => marked.add(said),
          chapterOf: (page) => page < 3 ? 'a' : 'b',
        ),
        device: mouth,
        title: 'A book',
        author: 'Someone',
        language: 'en-GB',
        choices: AloudChoices.saved(saved, save: (json) async => kept = json),
      );
    }

    test('goes from page to page, marks each sentence, and ends', () async {
      final reading = aloud();
      unawaited(reading.start());
      await pumpEventQueue();
      expect(reading.voices.map((voice) => voice.id), ['us', 'gb']);
      for (var i = 0; i < 4; i++) {
        await mouth.finish();
      }
      expect(mouth.said.map((said) => said.$1), [
        'One.',
        'Two.',
        'Three.',
        'Four.',
      ]);
      expect(mouth.said.first.$2, 'gb');
      expect(marked.map((said) => said?.page), [1, 1, 3, 3, null]);
      expect(reading.on, isFalse);
      expect(reading.error, isNull);
      expect(mouth.ended, isTrue);
    });

    test('the lock screen pauses, goes on and steps', () async {
      final reading = aloud();
      unawaited(reading.start());
      await pumpEventQueue();
      await mouth.finish();
      mouth.press('pause');
      await pumpEventQueue();
      expect(reading.status, AloudStatus.paused);
      expect(mouth.shown.last, isFalse);
      mouth.press('next');
      await pumpEventQueue();
      expect(marked.last?.text, 'Three.');
      expect(mouth.said, hasLength(2));
      mouth.press('toggle');
      await pumpEventQueue();
      expect(mouth.said.last.$1, 'Three.');
      expect(mouth.shown.last, isTrue);
      mouth.press('previous');
      await pumpEventQueue();
      expect(mouth.said.last.$1, 'Two.');
      expect(reading.status, AloudStatus.playing);
    });

    test('a new speed or voice is heard at once and kept', () async {
      final reading = aloud();
      unawaited(reading.start());
      await pumpEventQueue();
      unawaited(reading.setSpeed(1.5));
      await pumpEventQueue();
      unawaited(reading.setVoice('us'));
      await pumpEventQueue();
      expect(mouth.said, [
        ('One.', 'gb', 1.0),
        ('One.', 'gb', 1.5),
        ('One.', 'us', 1.5),
      ]);
      final next = aloud(saved: kept);
      unawaited(next.start());
      await pumpEventQueue();
      expect(mouth.said, [('One.', 'us', 1.5)]);
    });

    test('the sleep timer stops at the end of the chapter', () async {
      final reading = aloud()..setTimer(const SleepAtChapterEnd());
      unawaited(reading.start());
      await pumpEventQueue();
      await mouth.finish();
      await mouth.finish();
      expect(reading.status, AloudStatus.paused);
      expect(reading.timer, isNull);
      expect(mouth.said, hasLength(2));
      unawaited(reading.toggle());
      await pumpEventQueue();
      expect(mouth.said.last.$1, 'Three.');
    });

    test('never says it with a voice that needs a network', () async {
      final reading = aloud(
        voices: _voices.where((voice) => voice.network).toList(),
      );
      await reading.start();
      expect(reading.on, isFalse);
      expect(reading.error, noVoice.message);
      expect(mouth.said, isEmpty);
    });

    test('plays a book’s own recording, with no voice to choose', () async {
      mouth = _Mouth(const []);
      final reading = SentenceAloud(
        source: _Recorded(),
        device: mouth,
        title: 'A book',
        author: 'Someone',
        choices: AloudChoices(speed: 1.5),
      );
      unawaited(reading.start());
      await pumpEventQueue();
      expect(reading.narrated, isTrue);
      expect(reading.voices, isEmpty);
      await mouth.finish();
      await mouth.finish();
      expect(mouth.said, [
        ('a.mp3 0.0-1.0', null, 1.5),
        ('a.mp3 1.0-2.0', null, 1.5),
      ]);
      expect(reading.on, isFalse);
      expect(reading.error, isNull);
    });

    test('says so when there is nothing to read', () async {
      final reading = aloud(pages: ['', '']);
      await reading.start();
      expect(reading.error, noWords.message);
    });

    testWidgets('the bar fits a small phone at 200% text, and stops after its '
        'minutes', (tester) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearAllTestValues);
      final semantics = tester.ensureSemantics();
      final reading = aloud();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildPaperTheme(PaperTheme.day),
          home: Scaffold(body: ReadAloudBar(reading)),
        ),
      );
      unawaited(reading.start());
      await tester.pump();
      await tester.pump();
      expect(find.byTooltip('Pause reading'), findsOneWidget);
      expect(tester.getSemantics(find.bySemanticsLabel('Speed')).value, '1×');
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await tester.tap(find.bySemanticsLabel('Sleep timer'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('5 minutes'), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(reading.timer, const SleepAfter(5));
      await tester.pump(const Duration(minutes: 5));
      expect(reading.status, AloudStatus.paused);
      expect(find.byTooltip('Go on reading'), findsOneWidget);
      await tester.tap(find.byTooltip('Stop reading'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Go on reading'), findsNothing);
      semantics.dispose();
    });
  });
}
