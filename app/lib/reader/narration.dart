import 'dart:io';
import 'dart:isolate';

import 'package:path_provider/path_provider.dart';
import 'package:xml/xml.dart';

import '../data/book_file.dart';
import 'read_aloud.dart';

/// Words of an EPUB and the part of a recording they're read in (backlog
/// B15.6). Paths are the book's, unescaped. Without an [id] it's the whole
/// page, without an [end] the rest of the sound.
class Clip {
  const Clip(this.href, this.id, this.audio, this.begin, this.end);

  final String href;
  final String id;
  final String audio;
  final double begin;
  final double? end;
}

const _metrics = {'h': 3600.0, 'min': 60.0, 's': 1.0, 'ms': 0.001, '': 1.0};
final _count = RegExp(r'^(\d+(?:\.\d+)?)(h|min|s|ms|)$');
final _clock = RegExp(r'^\d+(?::\d+){1,2}(?:\.\d+)?$');

/// The seconds of a SMIL clock value, such as 0:01:05.5 or 2345ms.
double? clockSeconds(String? text) {
  final value = (text ?? '').trim().replaceFirst(RegExp('^npt='), '');
  if (_count.firstMatch(value) case final found?) {
    return double.parse(found.group(1)!) * _metrics[found.group(2)]!;
  }
  if (!_clock.hasMatch(value)) return null;
  return value
      .split(':')
      .fold<double>(0, (total, part) => total * 60 + double.parse(part));
}

/// A path in the book and its fragment, or null when it leads out of it.
(String, String)? _inBook(String? href, String from) {
  if (href == null || href.isEmpty) return null;
  final up = RegExp(r'^(?:\.\./)*').firstMatch(href)!.group(0)!.length ~/ 3;
  if (up > '/'.allMatches(from).length) return null;
  try {
    final base = Uri(scheme: 'https', host: 'book.invalid', path: '/$from');
    final to = base.resolve(href);
    if (to.host != base.host || to.scheme != base.scheme) return null;
    return (
      Uri.decodeComponent(to.path.substring(1)),
      Uri.decodeComponent(to.fragment),
    );
  } on FormatException {
    return null;
  } on ArgumentError {
    return null;
  }
}

/// Page and note numbers aren't read out.
const _unread = {'noteref', 'pagebreak'};

/// The clips of the SMIL file at [path], in reading order. The rules are in
/// design/narration.json, shared with the web (web/src/reader/narration.ts).
List<Clip> clipsOf(String smil, String path) {
  final XmlDocument document;
  try {
    document = XmlDocument.parse(smil);
  } on XmlException {
    return const [];
  }
  String? of(XmlElement? element, String name) => element?.attributes
      .where((attribute) => attribute.name.local == name)
      .firstOrNull
      ?.value;
  final clips = <Clip>[];
  for (final par in document.descendantElements) {
    if (par.localName != 'par') continue;
    final types = (of(par, 'type') ?? '').split(RegExp(r'\s+'));
    if (types.any(_unread.contains)) continue;
    XmlElement? child(String name) =>
        par.childElements.where((e) => e.localName == name).firstOrNull;
    final audio = child('audio');
    final text = _inBook(of(child('text'), 'src'), path);
    final sound = _inBook(of(audio, 'src'), path);
    if (text == null || sound == null) continue;
    final begin = clockSeconds(of(audio, 'clipBegin')) ?? 0;
    final end = clockSeconds(of(audio, 'clipEnd'));
    if (end != null && end <= begin) continue;
    clips.add(Clip(text.$1, text.$2, sound.$1, begin, end));
  }
  return clips;
}

/// A clip, and where it is in its chapter's file.
class NarratedClip {
  const NarratedClip(this.file, this.index, this.clip);

  final String file;
  final int index;
  final Clip clip;
}

/// An EPUB as its recording reads it, for [SentenceAloud]. Chapters without
/// one are passed over.
class NarratedSentences extends SentenceSource<NarratedClip> {
  NarratedSentences({
    required this.smil,
    required this.files,
    required this.read,
    required this.sound,
    required this.here,
    required this.shown,
    this.chapters = const {},
  });

  /// The SMIL file of each chapter that has one, in reading order.
  final Map<String, String> smil;

  /// Every chapter's file, in reading order.
  final List<String> files;

  /// A file of the book as text.
  final Future<String?> Function(String path) read;

  /// Where a player finds a recording.
  final Future<String> Function(String path) sound;

  /// The file being shown, how far into it the page is, and the ids that start
  /// on the page when that's known.
  final ({String file, double progression, Set<String>? ids}) Function() here;
  final Future<void> Function(Clip? clip) shown;

  /// Ids the contents point to, by file: a file can have several chapters.
  final Map<String, Set<String>> chapters;

  late final _narrated = [
    for (final file in files)
      if (smil.containsKey(file)) file,
  ];
  final _clips = <String, Future<List<NarratedClip>>>{};

  Future<List<NarratedClip>> _of(String file) {
    final from = smil[file]!;
    return _clips[file] ??= read(from).then(
      (text) => [
        for (final (index, clip)
            in (text == null ? const <Clip>[] : clipsOf(text, from)).indexed)
          NarratedClip(file, index, clip),
      ],
    );
  }

  Future<NarratedClip?> _from(int index, int step) async {
    for (var i = index; i >= 0 && i < _narrated.length; i += step) {
      final said = await _of(_narrated[i]);
      if (said.isNotEmpty) return step > 0 ? said.first : said.last;
    }
    return null;
  }

  @override
  Future<NarratedClip?> first() async {
    final (:file, :progression, :ids) = here();
    if (smil.containsKey(file)) {
      final said = await _of(file);
      final first = said
          .where((one) => ids?.contains(one.clip.id) ?? false)
          .firstOrNull;
      if (first != null) return first;
      // One that runs over the page, or a page that hasn't said what's on it.
      if (said.isNotEmpty) {
        return said[(progression * said.length).floor().clamp(
          0,
          said.length - 1,
        )];
      }
    }
    final at = files.indexOf(file);
    final next = _narrated.indexWhere((one) => files.indexOf(one) > at);
    return next < 0 ? null : _from(next, 1);
  }

  @override
  Future<NarratedClip?> after(NarratedClip said) async =>
      (await _of(said.file)).elementAtOrNull(said.index + 1) ??
      await _from(_narrated.indexOf(said.file) + 1, 1);

  @override
  Future<NarratedClip?> before(NarratedClip said) async => said.index > 0
      ? (await _of(said.file))[said.index - 1]
      : await _from(_narrated.indexOf(said.file) - 1, -1);

  @override
  String words(NarratedClip said) => '';

  @override
  Future<Sound> recording(NarratedClip said) async => (
    path: await sound(said.clip.audio),
    begin: said.clip.begin,
    end: said.clip.end,
  );

  @override
  bool get narrated => true;

  @override
  Future<void> show(NarratedClip? said) => shown(said?.clip);

  final _starts = <String, List<int>>{};

  @override
  Future<Object?> chapter(NarratedClip said) async {
    final ids = chapters[said.file] ?? const {};
    final starts = _starts[said.file] ??= [
      for (final one in await _of(said.file))
        if (ids.contains(one.clip.id)) one.index,
    ];
    return (said.file, starts.where((at) => at <= said.index).length);
  }
}

/// The recordings of the open book that are being played, as files of their
/// own: a player can't look inside an EPUB. Only the last two are kept.
class NarrationFiles {
  NarrationFiles(this.epub, {Future<Directory> Function()? directory})
    : _directory = directory ?? getTemporaryDirectory;

  final String epub;
  final Future<Directory> Function() _directory;
  final _kept = <String, Future<String>>{};
  Directory? _own;
  int _count = 0;

  Future<String> path(String audio) {
    final known = _kept.remove(audio);
    if (known != null) return _kept[audio] = known;
    final taken = _take(audio);
    _kept[audio] = taken;
    // One that couldn't be taken is tried again the next time.
    taken.onError<Object>((_, _) {
      _kept.remove(audio);
      return '';
    }).ignore();
    while (_kept.length > 2) {
      final old = _kept.remove(_kept.keys.first)!;
      old.then((path) => File(path).delete()).ignore();
    }
    return taken;
  }

  Future<String> _take(String audio) async {
    final own = _own ??= await (await _directory()).createTemp('narration-');
    // Players go by the name's ending.
    final ending = RegExp(r'\.\w{1,5}$').firstMatch(audio)?.group(0) ?? '';
    final to = '${own.path}/${_count++}$ending';
    final from = epub;
    await Isolate.run(() => extractFromEpub(from, audio, to));
    return to;
  }

  Future<void> clear() async {
    _kept.clear();
    final own = _own;
    _own = null;
    if (own != null) await own.delete(recursive: true).catchError((_) => own);
  }
}
