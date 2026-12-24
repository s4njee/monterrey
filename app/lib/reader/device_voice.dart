import 'package:flutter/services.dart';

import 'read_aloud.dart';
import 'read_aloud_rules.dart';

/// The device's own voices, which go on with the screen locked, and the lock
/// screen's and headphones' controls (backlog B15.5): BookVoice in
/// AppDelegate.swift and BookVoice.kt.
class DeviceVoice {
  static const _channel = MethodChannel('dev.monterrey/speech');

  Future<List<BookVoice>> voices() async => [
    for (final voice
        in await _channel.invokeListMethod<Map<Object?, Object?>>('voices') ??
            const <Map<Object?, Object?>>[])
      BookVoice(
        id: voice['id']! as String,
        name: voice['name']! as String,
        language: voice['language']! as String,
        network: voice['network']! as bool,
      ),
  ];

  /// Shows the book on the lock screen; [command] is told what's pressed there
  /// or on headphones: play, pause, toggle, next or previous.
  Future<void> begin(
    String title,
    String author,
    void Function(String command) command,
  ) {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'command') command(call.arguments as String);
    });
    return _channel.invokeMethod('begin', {'title': title, 'author': author});
  }

  /// Says it, until its end (true) or [stop] (false).
  Future<bool> speak(String text, {String? voice, double speed = 1}) async =>
      await _channel.invokeMethod<bool>('speak', {
        'text': text,
        'voice': voice,
        'speed': speed,
      }) ??
      false;

  /// Plays a part of a book's recording (B15.6), until its end (true) or [stop]
  /// (false). It goes on into the next part unless something else is asked, so
  /// that there's no gap between two sentences.
  Future<bool> play(Sound sound, {double speed = 1}) async =>
      await _channel.invokeMethod<bool>('play', {
        'path': sound.path,
        'begin': sound.begin,
        'end': sound.end,
        'speed': speed,
      }) ??
      false;

  Future<void> stop() => _channel.invokeMethod('stop');

  /// What the lock screen shows.
  Future<void> playing(bool playing) =>
      _channel.invokeMethod('playing', {'playing': playing});

  Future<void> end() {
    _channel.setMethodCallHandler(null);
    return _channel.invokeMethod('end');
  }
}
