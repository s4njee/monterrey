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
