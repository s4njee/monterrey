import 'dart:math';

import 'lookup.dart' show sentenceStop;

/// What read aloud says and with which voice (backlog B15.5). The web has the
/// same (web/src/reader/readAloudRules.ts); the cases are in
/// design/read-aloud.json.
const aloudSpeeds = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0];

/// Minutes until it stops by itself.
const aloudTimers = [5, 10, 15, 30, 45, 60];
const maxSentence = 400;

/// A voice of the device.
class BookVoice {
  const BookVoice({
    required this.id,
    required this.name,
    required this.language,
    required this.network,
  });

  final String id;
  final String name;
  final String language;

  /// Its speech is made elsewhere, so the text would leave the device.
  final bool network;
}

final _says = RegExp(r'[\p{L}\p{N}]', unicode: true);
final _space = RegExp(r'\s');
final _small = RegExp(r'^\s*\p{Ll}', unicode: true);
final _halfPair = RegExp(r'[\ud800-\udbff]$');

/// The words as they are spoken, or nothing when there are none.
String speakable(String text) => _says.hasMatch(text)
    ? text.replaceAll('\u00AD', '').replaceAll(RegExp(r'\s+'), ' ').trim()
    : '';

/// Where each sentence of [text] starts and ends, without the space around it.
List<(int, int)> sentencesOf(String text) {
  final found = <(int, int)>[];
  void add(int start, int end) {
    while (start < end && _space.hasMatch(text[start])) {
      start++;
    }
    while (end > start && _space.hasMatch(text[end - 1])) {
      end--;
    }
    while (end - start > maxSentence) {
      final part = text.substring(start, start + maxSentence);
      final pause = [
        for (final mark in const [', ', '; ', ': ', '、', '，', '— '])
          part.lastIndexOf(mark),
      ].reduce(max);
      final space = part.lastIndexOf(' ');
      final cut = pause > maxSentence / 3
          ? pause + 1
          : space > 0
          ? space
          : maxSentence - (_halfPair.hasMatch(part) ? 1 : 0);
      if (_says.hasMatch(text.substring(start, start + cut))) {
        found.add((start, start + cut));
      }
      start += cut;
      while (start < end && _space.hasMatch(text[start])) {
        start++;
      }
    }
    if (end > start && _says.hasMatch(text.substring(start, end))) {
      found.add((start, end));
    }
  }

  var start = 0;
  for (final match in sentenceStop.allMatches(text)) {
    // “Stop!” he said.
    if (_small.hasMatch(
      text.substring(match.end, min(text.length, match.end + 40)),
    )) {
      continue;
    }
    add(start, match.end);
    start = match.end;
  }
  add(start, text.length);
  return found;
}

List<String> _parts(String language) =>
    language.toLowerCase().split(RegExp('[-_]'));

/// The language of a tag, without its country.
String aloudTongue(String? language) =>
    language == null ? '' : _parts(language).first;

/// The device's own voices for a book in [language], or all of them when it
/// has none.
List<BookVoice> offeredVoices(List<BookVoice> voices, String? language) {
  final own = [
    for (final voice in voices)
      if (!voice.network) voice,
  ];
  final tongue = aloudTongue(language);
  final spoken = [
    for (final voice in own)
      if (tongue.isNotEmpty && aloudTongue(voice.language) == tongue) voice,
  ];
  return spoken.isEmpty ? own : spoken;
}

/// [saved], or the voice of the book's own country, or else of the [device]'s.
BookVoice? chosenVoice(
  List<BookVoice> voices,
  String? language,
  String? saved, [
  String? device,
]) {
  final offered = offeredVoices(voices, language);
  String country(String? tag) => tag == null ? '' : _parts(tag).join('-');
  BookVoice? where(bool Function(BookVoice voice) test) =>
      offered.where(test).firstOrNull;
  return where((voice) => voice.id == saved) ??
      where((voice) => country(voice.language) == country(language)) ??
      where((voice) => country(voice.language) == country(device)) ??
      offered.firstOrNull;
}
