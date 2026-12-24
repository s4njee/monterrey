import 'dart:async';
import 'dart:ui';

import 'package:flutter_readium/flutter_readium.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monterrey/reader/read_aloud.dart';
import 'package:monterrey/reader/readium_aloud.dart';

/// Readium, writing down what it's asked.
class _Readium implements FlutterReadium {
  _Readium(this.voices);

  final List<ReaderTTSVoice> voices;
  final asked = <String>[];
  TTSPreferences? speech;
  final states = StreamController<ReadiumTimebasedState>.broadcast();

  @override
  Stream<ReadiumTimebasedState> get onTimebasedPlayerStateChanged =>
      states.stream;

  @override
  Stream<ReadiumExternalPlaybackCommand> get onExternalPlaybackCommand =>
      const Stream.empty();

  @override
  Future<List<ReaderTTSVoice>> ttsGetAvailableVoices() async => voices;

  @override
  Future<void> ttsSetPreferences(TTSPreferences preferences) async {
    asked.add('preferences');
    speech = preferences;
  }

  @override
  dynamic noSuchMethod(Invocation call) {
    asked.add('${call.memberName}'.split('"')[1]);
    return Future<void>.value();
  }
}

ReaderTTSVoice _voice(String id, String language, {bool network = false}) =>
    ReaderTTSVoice(
      identifier: id,
      name: id,
      language: language,
      networkRequired: network,
      active: null,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  (ReadiumAloud, _Readium) make(
    List<ReaderTTSVoice> voices, {
    bool narrated = false,
  }) {
    final readium = _Readium(voices);
    return (
      ReadiumAloud(
        readium: readium,
        narrated: narrated,
        tint: const Color(0xFF000000),
        here: () => null,
        choices: AloudChoices(speed: 1.5),
        language: 'en',
        deviceLanguage: 'en-GB',
      ),
      readium,
    );
  }

  Future<void> tell(_Readium readium, TimebasedState state, [String? href]) {
    readium.states.add(
      ReadiumTimebasedState(
        state: state,
        currentLocator: href == null
            ? null
            : Locator(href: href, type: 'application/xhtml+xml'),
      ),
    );
    return pumpEventQueue();
  }

  test('has a voice of the device for every language, never one that needs a '
      'network', () async {
    final (aloud, readium) = make([
      _voice('cloud', 'en-GB', network: true),
      _voice('ann', 'en-US'),
      _voice('bea', 'en-GB'),
      _voice('claire', 'fr-FR'),
      _voice('nuage', 'de-DE', network: true),
    ]);
    await aloud.start();
    expect(aloud.voice, 'bea');
    expect(aloud.voices.map((voice) => voice.id), ['ann', 'bea']);
    expect(readium.speech!.speed, 1.5);
    expect(readium.speech!.voiceIdentifier, 'bea');
    expect(readium.speech!.voices, {
      'en': 'bea',
      'fr': 'claire',
      'en-GB': 'bea',
    });
    expect(readium.asked.last, 'play');
    expect(
      readium.asked.indexOf('preferences'),
      lessThan(readium.asked.indexOf('play')),
    );
  });

  test('says so when every voice needs a network', () async {
    final (aloud, readium) = make([_voice('cloud', 'en-GB', network: true)]);
    await aloud.start();
    expect(aloud.on, isFalse);
    expect(aloud.error, noVoice.message);
    expect(readium.asked, isNot(contains('play')));
    expect(readium.asked.last, 'stop');
  });

  test('follows the lock screen, and ends with the book', () async {
    final (aloud, readium) = make([_voice('bea', 'en-GB')]);
    await aloud.start();
    await tell(readium, TimebasedState.playing, 'one.xhtml');
    await tell(readium, TimebasedState.paused, 'one.xhtml');
    expect(aloud.status, AloudStatus.paused);
    await aloud.toggle();
    expect(readium.asked.last, 'resume');
    expect(aloud.status, AloudStatus.playing);
    await tell(readium, TimebasedState.ended);
    expect(aloud.on, isFalse);
    expect(aloud.error, isNull);
  });

  test('stops at the end of the chapter', () async {
    final (aloud, readium) = make([_voice('bea', 'en-GB')]);
    await aloud.start();
    aloud.setTimer(const SleepAtChapterEnd());
    await tell(readium, TimebasedState.playing, 'one.xhtml');
    await tell(readium, TimebasedState.playing, 'one.xhtml');
    expect(aloud.status, AloudStatus.playing);
    await tell(readium, TimebasedState.playing, 'two.xhtml');
    expect(readium.asked.last, 'pause');
    expect(aloud.status, AloudStatus.paused);
    expect(aloud.timer, isNull);
  });

  test('plays the book’s own recording, with no voice to choose', () async {
    final (aloud, readium) = make(const [], narrated: true);
    await aloud.start();
    expect(readium.asked, ['setDecorationStyle', 'audioEnable', 'play']);
    expect(aloud.voices, isEmpty);
    await aloud.setSpeed(2);
    expect(readium.asked.last, 'audioSetPreferences');
  });
}
