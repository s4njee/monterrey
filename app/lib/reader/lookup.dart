// Looking up a selected word (backlog F6.2, R4.7). iOS has the system Look Up
// in the selection menu. Android has no system dictionary: Look up offers the
// apps that handle selected text (dictionaries, Translate), or Wiktionary when
// there are none. The rules and their cases are shared with the web:
// design/lookup.json.
import 'package:flutter/services.dart';

const lookupMaxWords = 4;
const lookupMaxLength = 60;

final _edges = RegExp(r'^[^\p{L}\p{N}]+|[^\p{L}\p{N}]+$', unicode: true);
final _letter = RegExp(r'\p{L}', unicode: true);

/// The word or short phrase to look up in [text], or null when it isn't one.
String? lookupTerm(String text) {
  final term = text.replaceAll(RegExp(r'\s+'), ' ').replaceAll(_edges, '');
  if (term.isEmpty ||
      !_letter.hasMatch(term) ||
      term.length > lookupMaxLength) {
    return null;
  }
  return term.split(' ').length <= lookupMaxWords ? term : null;
}

/// Wiktionary's search for [term], in the book's [language] (a BCP 47 tag)
/// or English.
String wiktionaryUrl(String term, [String? language]) {
  final primary = (language ?? '').split('-').first.toLowerCase();
  final edition = RegExp(r'^[a-z]{2,3}$').hasMatch(primary) ? primary : 'en';
  return 'https://$edition.wiktionary.org/w/index.php'
      '?search=${Uri.encodeComponent(term)}';
}

const _channel = MethodChannel('dev.monterrey/lookup');

/// Android: offers the apps that handle selected text, or opens Wiktionary.
Future<void> lookUpOnAndroid(String term, String? language) =>
    _channel.invokeMethod<void>('lookUp', {
      'text': term,
      'fallback': wiktionaryUrl(term, language),
    });

/// Android: hands [text] to the system's translator, an app that offers to
/// translate text (B4.6). False when there is none. iOS has Translate in its
/// own selection menu.
Future<bool> translateOnAndroid(String text) async {
  try {
    return await _channel.invokeMethod<bool>('translate', {'text': text}) ??
        false;
  } catch (_) {
    return false;
  }
}

/// iOS: shows the system's dictionary for [term].
Future<void> lookUpOnIOS(String term) =>
    _channel.invokeMethod<void>('lookUp', {'text': term});

/// Opens a web page in the browser.
Future<void> openInBrowser(String url) =>
    _channel.invokeMethod<void>('open', {'url': url});

/// Android: lets go of the text selected in the book, which stays selected
/// under a panel opened from its menu.
Future<void> clearSelectionOnAndroid() async {
  try {
    await _channel.invokeMethod<void>('clearSelection');
  } catch (_) {
    // Only looks untidy.
  }
}

/// How a word is filed in a dictionary: lower case, with straight apostrophes
/// and single spaces.
String dictionaryKey(String word) => word
    .toLowerCase()
    .replaceAll(RegExp('[’‘]'), "'")
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim();

final _english = RegExp(r"^[a-z]+('s|')?$");
final _shortSound = RegExp(r'[^aeiou][aeiou][^aeiou]$');

/// The keys to look [term] up by in an installed dictionary, best first: the
/// word, then the ones it may be an English ending of (B4.6).
List<String> dictionaryForms(String term) {
  final key = dictionaryKey(term);
  final forms = {key};
  if (!_english.hasMatch(key)) return [key];
  void add(String form) {
    if (form.length >= 2) forms.add(form);
  }

  void single(String stem) {
    final n = stem.length;
    if (n > 2 && stem[n - 1] == stem[n - 2] && !'aeiou'.contains(stem[n - 1])) {
      add(stem.substring(0, n - 1));
    }
  }

  var w = key;
  if (w.endsWith("'s")) {
    w = w.substring(0, w.length - 2);
  } else if (w.endsWith("'")) {
    w = w.substring(0, w.length - 1);
  }
  add(w);
  final n = w.length;
  if (w.endsWith('s') && !w.endsWith('ss') && n > 3) {
    if (w.endsWith('ies') && n > 4) add('${w.substring(0, n - 3)}y');
    add(w.substring(0, n - 1));
    if (w.endsWith('es')) add(w.substring(0, n - 2));
  } else if (w.endsWith('ed') && n > 3) {
    if (w.endsWith('ied') && n > 4) add('${w.substring(0, n - 3)}y');
    add(w.substring(0, n - 1));
    add(w.substring(0, n - 2));
    single(w.substring(0, n - 2));
  } else if (w.endsWith('ing') && n > 4) {
    final stem = w.substring(0, n - 3);
    if (_shortSound.hasMatch(stem)) {
      add('${stem}e');
      add(stem);
    } else {
      add(stem);
      add('${stem}e');
    }
    single(stem);
  }
  return forms.toList();
}

const sentenceMaxLength = 300;

/// How a sentence ends.
final sentenceStop = RegExp(
  r'''(?:(?:(?<!\b(?:Mr|Mrs|Ms|Dr|St|Prof|[A-Z]))\.|[!?…])[.!?…]*["'”’»)\]]*(?=\s|$)|[。！？]+[」』”’）]*)''',
  unicode: true,
);
final _paragraph = RegExp(r'\n[^\S\n]*\n');
final _spaces = RegExp(r'\s+');

/// The sentence [word] is in, from the text before and after it (B4.7).
String sentenceAround(String before, String word, String after) {
  var left = before.split(_paragraph).last.replaceAll(_spaces, ' ');
  var right = after.split(_paragraph).first.replaceAll(_spaces, ' ');
  var start = 0;
  for (final match in sentenceStop.allMatches(left)) {
    if (match.end < left.length || RegExp(r'[。！？」』）]$').hasMatch(match[0]!)) {
      start = match.end;
    }
  }
  left = left.substring(start).trimLeft();
  final end = sentenceStop.firstMatch(right);
  if (end != null) right = right.substring(0, end.end);
  right = right.trimRight();
  if (left.length + word.length + right.length > sentenceMaxLength) {
    final room = ((sentenceMaxLength - word.length) ~/ 2 - 1).clamp(
      0,
      sentenceMaxLength,
    );
    if (left.length > room) {
      final cut = left.substring(left.length - room);
      final space = cut.indexOf(' ');
      left =
          '…${space < 0 ? cut.replaceFirst(RegExp(r'^[\udc00-\udfff]'), '') : cut.substring(space + 1)}';
    }
    if (right.length > room) {
      final cut = right.substring(0, room);
      final space = cut.lastIndexOf(' ');
      right =
          '${space < 0 ? cut.replaceFirst(RegExp(r'[\ud800-\udbff]$'), '') : cut.substring(0, space)}…';
    }
  }
  return left + word.replaceAll(_spaces, ' ') + right;
}

/// A translation service that opens in the browser, where the system has no
/// translator (B4.6).
enum TranslateService {
  google(
    'Google Translate',
    'https://translate.google.com/?sl=auto&tl={to}&op=translate&text={text}',
  ),
  deepl('DeepL', 'https://www.deepl.com/translator#auto/{to}/{text}'),
  bing(
    'Bing Translator',
    'https://www.bing.com/translator?from=auto&to={to}&text={text}',
  );

  const TranslateService(this.label, this.url);
  final String label;
  final String url;

  static TranslateService? byName(String? name) => values.asNameMap()[name];

  /// The page for [text], translated to the language [to] (a BCP 47 tag).
  String page(String text, String? to) {
    final primary = (to ?? '').split(RegExp('[-_]')).first.toLowerCase();
    final language = RegExp(r'^[a-z]{2,3}$').hasMatch(primary) ? primary : 'en';
    return url
        .replaceFirst('{to}', language)
        .replaceFirst('{text}', Uri.encodeComponent(translateText(text)));
  }
}

const translateMaxLength = 1500;

/// The text sent to a translator: one line, and not cut inside a character.
String translateText(String text) {
  final line = text.replaceAll(_spaces, ' ').trim();
  return line.length <= translateMaxLength
      ? line
      : line
            .substring(0, translateMaxLength)
            .replaceFirst(RegExp(r'[\ud800-\udbff]$'), '');
}
