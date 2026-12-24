import 'dart:async';
import 'dart:io';
import 'dart:ui' show Color;

import 'package:flutter_readium/flutter_readium.dart';

import 'read_aloud.dart';
import 'read_aloud_rules.dart';

/// Reads an EPUB aloud with Readium: the device's voice, or the recording that
/// came with the book ([narrated], backlog B15.6). Readium cuts the sentences,
/// marks them, turns the pages, and has the lock screen's controls.
class ReadiumAloud extends ReadAloud {
  ReadiumAloud({
    required this.readium,
    required this.narrated,
    required this.tint,
    required this.here,
    required super.choices,
    super.language,
    super.deviceLanguage,
  });

  final FlutterReadium readium;

  @override
  final bool narrated;

  /// The mark on the sentence being said.
  final Color tint;

  /// The page being shown.
  final Locator? Function() here;

  final _subscriptions = <StreamSubscription<Object?>>[];
  List<BookVoice> _all = const [];
  Locator? _said;
  bool _starting = false;

  @override
  Future<void> start() async {
    status = AloudStatus.playing;
    error = null;
    _starting = true;
    changed();
    try {
      await _listen();
      if (narrated) {
        await readium.setDecorationStyle(_mark, null);
        await readium.audioEnable(
          prefs: AudioPreferences(speed: speed),
          fromLocator: here(),
        );
      } else {
        await readium.ttsEnable(_preferences);
        _all = [
          for (final voice in await readium.ttsGetAvailableVoices())
            BookVoice(
              id: voice.identifier,
              name: voice.name,
              language: voice.language,
              network: voice.networkRequired,
            ),
        ];
        chooseFrom(_all);
        changed();
        await readium.ttsSetPreferences(_preferences);
        await readium.setDecorationStyle(_mark, null);
      }
      if (!on) return;
      await readium.play(null);
    } catch (why) {
      await stop(why);
    } finally {
      _starting = false;
    }
  }

  ReaderDecorationStyle get _mark =>
      ReaderDecorationStyle(style: DecorationStyle.highlight, tint: tint);

  TTSPreferences get _preferences {
    // Android takes a voice for each language, and would otherwise pick its
    // own for a passage in another one, which could need a network.
    final each = <String, String>{};
    for (final voice in _all) {
      if (!voice.network) {
        each.putIfAbsent(aloudTongue(voice.language), () => voice.id);
      }
    }
    final chosen = _all.where((one) => one.id == voice).firstOrNull;
    if (chosen != null) {
      each[aloudTongue(chosen.language)] = chosen.id;
      each[chosen.language] = chosen.id;
      if (language case final String book) each[book] = chosen.id;
    }
    return TTSPreferences(
      speed: speed,
      voiceIdentifier: voice,
      voices: each,
      pageBreakBehavior: PageBreakBehavior.skip,
    );
  }

  Future<void> _listen() async {
    if (_subscriptions.isNotEmpty) return;
    _subscriptions
      ..add(readium.onTimebasedPlayerStateChanged.listen(_told))
      ..add(
        readium.onExternalPlaybackCommand.listen((command) {
          // On iOS the button of a headset, pressed to go on, has Readium start
          // over from where reading began: back to where it was.
          if (Platform.isIOS &&
              command.action == ExternalPlaybackCommandAction.togglePlayPause &&
              !narrated &&
              status == AloudStatus.paused) {
            if (_said case final Locator at) unawaited(readium.play(at));
          }
        }),
      );
  }

  void _told(ReadiumTimebasedState state) {
    if (!on) return;
    final at = state.currentLocator;
    if (at != null) {
      final before = _said;
      _said = at;
      if (before != null &&
          timer is SleepAtChapterEnd &&
          _chapter(before) != _chapter(at)) {
        timer = null;
        unawaited(pause());
        changed();
        return;
      }
    }
    switch (state.state) {
      case TimebasedState.playing || TimebasedState.loading:
        _become(AloudStatus.playing);
      case TimebasedState.paused:
        if (!_starting) _become(AloudStatus.paused);
      case TimebasedState.ended:
        unawaited(stop());
      case TimebasedState.none:
        // Before it begins, too.
        if (!_starting && _said != null) unawaited(stop());
      case TimebasedState.failure:
        unawaited(stop(state));
    }
  }

  void _become(AloudStatus now) {
    if (status == now) return;
    status = now;
    changed();
  }

  static String _chapter(Locator at) => at.locations?.tocHref ?? at.href;

  @override
  Future<void> pause() async {
    if (status != AloudStatus.playing) return;
    _become(AloudStatus.paused);
    await readium.pause();
  }

  @override
  Future<void> resume() async {
    _become(AloudStatus.playing);
    await readium.resume();
  }

  @override
  Future<void> step(bool forward) =>
      forward ? readium.next() : readium.previous();

  @override
  Future<void> choicesChanged() => narrated
      ? readium.audioSetPreferences(AudioPreferences(speed: speed))
      : readium.ttsSetPreferences(_preferences);

  @override
  Future<void> stop([Object? why]) async {
    _said = null;
    final listening = [..._subscriptions];
    _subscriptions.clear();
    await super.stop(why);
    for (final subscription in listening) {
      await subscription.cancel();
    }
    if (listening.isNotEmpty) await readium.stop();
  }
}
