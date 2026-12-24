import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../data/api.dart';
import 'device_voice.dart';
import 'read_aloud_rules.dart';

/// Stops reading by itself after so many minutes, or at the chapter's end.
sealed class SleepTimer {
  const SleepTimer();
}

class SleepAfter extends SleepTimer {
  const SleepAfter(this.minutes);
  final int minutes;

  @override
  bool operator ==(Object other) =>
      other is SleepAfter && other.minutes == minutes;

  @override
  int get hashCode => minutes;
}

class SleepAtChapterEnd extends SleepTimer {
  const SleepAtChapterEnd();
}

enum AloudStatus { off, playing, paused }

/// The speed, and the voice for each language, kept on this device.
class AloudChoices {
  AloudChoices({this.speed = 1, Map<String, String>? voices, this.save})
    : voices = {...?voices};

  factory AloudChoices.saved(
    String? json, {
    Future<void> Function(String)? save,
  }) {
    try {
      final value = jsonDecode(json ?? '{}') as Map<String, dynamic>;
      final speed = (value['speed'] as num?)?.toDouble() ?? 1;
      return AloudChoices(
        speed: aloudSpeeds.contains(speed) ? speed : 1,
        voices: (value['voices'] as Map?)?.cast<String, String>(),
        save: save,
      );
    } catch (_) {
      return AloudChoices(save: save);
    }
  }

  double speed;
  final Map<String, String> voices;
  final Future<void> Function(String)? save;

  void keep() => unawaited(
    save
        ?.call(jsonEncode({'speed': speed, 'voices': voices}))
        .catchError((Object _) {}),
  );
}

const noVoice = AppError(
  'This device has no voice of its own. Add one in its speech settings.',
);
const noWords = AppError('There are no words to read from here on.');

/// Reads a book aloud: each sentence is marked, and the pages turn to it
/// (backlog B15.5). [ReadiumAloud] does it for EPUBs, [SentenceAloud] for PDFs
/// and for the recording that came with an EPUB (B15.6).
abstract class ReadAloud extends ChangeNotifier {
  ReadAloud({required this.choices, this.language, this.deviceLanguage})
    : speed = choices.speed;

  final AloudChoices choices;

  /// The book's, and the device's, as tags like en-GB.
  final String? language;
  final String? deviceLanguage;

  AloudStatus status = AloudStatus.off;

  /// The book's own recording is played, so there's no voice to choose (B15.6).
  bool get narrated => false;

  /// What there is to choose from, and the one chosen.
  List<BookVoice> voices = const [];
  String? voice;
  double speed;
  SleepTimer? timer;

  /// Why it couldn't be read, once it has stopped.
  String? error;

  Timer? _clock;
  bool _disposed = false;

  bool get on => status != AloudStatus.off;

  @protected
  void changed() {
    if (!_disposed) notifyListeners();
  }

  /// Chooses among the device's voices, or throws [noVoice].
  @protected
  void chooseFrom(List<BookVoice> all) {
    final chosen = chosenVoice(
      all,
      language,
      choices.voices[aloudTongue(language)],
      deviceLanguage,
    );
    if (chosen == null) throw noVoice;
    voices = offeredVoices(all, language);
    voice = chosen.id;
  }

  /// Starts at the page being shown.
  Future<void> start();
  Future<void> pause();
  Future<void> resume();

  /// A sentence on, or back.
  Future<void> step(bool forward);

  /// Has a changed speed or voice heard.
  @protected
  Future<void> choicesChanged();

  /// Stops for good, telling why when it wasn't asked to.
  @mustCallSuper
  Future<void> stop([Object? why]) async {
    _clock?.cancel();
    timer = null;
    status = AloudStatus.off;
    error = switch (why) {
      null => null,
      final AppError known => known.message,
      _ => 'This device could not read aloud. Check its speech settings.',
    };
    changed();
  }

  Future<void> toggle() => switch (status) {
    AloudStatus.off => start(),
    AloudStatus.playing => pause(),
    AloudStatus.paused => resume(),
  };

  Future<void> setSpeed(double value) {
    choices.speed = speed = value;
    choices.keep();
    changed();
    return choicesChanged();
  }

  Future<void> setVoice(String id) {
    choices.voices[aloudTongue(language)] = voice = id;
    choices.keep();
    changed();
    return choicesChanged();
  }

  void setTimer(SleepTimer? value) {
    _clock?.cancel();
    timer = value;
    if (value case SleepAfter(:final minutes)) {
      _clock = Timer(Duration(minutes: minutes), () {
        timer = null;
        unawaited(pause());
        changed();
      });
    }
    changed();
  }

  /// The message about [error] has been read.
  void dismiss() {
    error = null;
    changed();
  }

  @override
  void dispose() {
    _disposed = true;
    _clock?.cancel();
    super.dispose();
  }
}

/// A part of a sound file, in seconds; without an end it's the rest of it.
typedef Sound = ({String path, double begin, double? end});

/// A sentence, and where the next and the one before it are.
abstract class SentenceSource<S> {
  /// The book's own recording is played, instead of a voice (B15.6).
  bool get narrated => false;

  /// Where that is for a sentence.
  Future<Sound> recording(S said) => throw UnsupportedError('no recording');

  /// The first on the page being shown.
  Future<S?> first();
  Future<S?> after(S said);
  Future<S?> before(S said);

  /// As it's spoken.
  String words(S said);

  /// Marks it and turns to its page; null takes the mark away.
  Future<void> show(S? said);

  /// Which chapter it's in, for stopping at the end of one.
  Future<Object?> chapter(S said);
}

/// Has the device's voice say one sentence after another, as the web reader
/// does (web/src/reader/readAloud.ts).
class SentenceAloud<S extends Object> extends ReadAloud {
  SentenceAloud({
    required this.source,
    required this.device,
    required this.title,
    required this.author,
    required super.choices,
    super.language,
    super.deviceLanguage,
  });

  final SentenceSource<S> source;
  final DeviceVoice device;
  final String title;
  final String author;

  @override
  bool get narrated => source.narrated;

  /// Counts what was asked, so what's no longer wanted ends by itself.
  int _run = 0;
  S? _at;

  @override
  Future<void> start() async {
    final run = ++_run;
    _at = null;
    status = AloudStatus.playing;
    error = null;
    changed();
    try {
      if (!narrated) chooseFrom(await device.voices());
      final first = await source.first();
      if (run != _run) return;
      if (first == null) throw noWords;
      await device.begin(title, author, _command);
      if (run != _run) return;
      await _play(first);
    } catch (why) {
      if (run == _run) await stop(why);
    }
  }

  void _command(String command) {
    switch (command) {
      case 'play' when status == AloudStatus.paused:
        unawaited(resume());
      case 'pause' when status == AloudStatus.playing:
        unawaited(pause());
      case 'toggle' when on:
        unawaited(toggle());
      case 'next' || 'previous' when on:
        unawaited(step(command == 'next'));
    }
  }

  Future<void> _play(S from) async {
    final run = ++_run;
    status = AloudStatus.playing;
    changed();
    try {
      await device.playing(true);
      S? said = from;
      while (said != null) {
        if (run != _run) return;
        _at = said;
        await source.show(said);
        if (run != _run) return;
        final bool done;
        if (narrated) {
          final sound = await source.recording(said);
          if (run != _run) return;
          done = await device.play(sound, speed: speed);
        } else {
          done = await device.speak(
            source.words(said),
            voice: voice,
            speed: speed,
          );
        }
        if (run != _run || !done) return;
        final next = await source.after(said);
        if (run != _run) return;
        if (next != null &&
            timer is SleepAtChapterEnd &&
            await source.chapter(next) != await source.chapter(said)) {
          if (run != _run) return;
          _at = next;
          timer = null;
          await pause();
          return;
        }
        said = next;
      }
      await stop();
    } catch (why) {
      if (run == _run) await stop(why);
    }
  }

  /// Going on says the sentence again from its start.
  @override
  Future<void> pause() async {
    if (status != AloudStatus.playing) return;
    _run++;
    status = AloudStatus.paused;
    changed();
    await device.stop();
    if (status == AloudStatus.paused) await device.playing(false);
  }

  @override
  Future<void> resume() async {
    final at = _at;
    if (at == null) return start();
    final run = ++_run;
    await device.stop();
    if (run == _run) await _play(at);
  }

  @override
  Future<void> step(bool forward) async {
    final at = _at;
    if (at == null || !on) return;
    final run = ++_run;
    await device.stop();
    final S next;
    try {
      next = await (forward ? source.after(at) : source.before(at)) ?? at;
      if (run != _run) return;
      _at = next;
      if (status == AloudStatus.paused) return await source.show(next);
    } catch (why) {
      if (run == _run) await stop(why);
      return;
    }
    await _play(next);
  }

  @override
  Future<void> choicesChanged() async {
    if (status == AloudStatus.playing) await resume();
  }

  @override
  Future<void> stop([Object? why]) async {
    _run++;
    _at = null;
    await super.stop(why);
    try {
      await source.show(null);
    } finally {
      try {
        await device.end();
      } on MissingPluginException {
        // Tests.
      }
    }
  }
}
