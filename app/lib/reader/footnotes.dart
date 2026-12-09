import 'dart:convert';
import 'dart:isolate';

import 'package:archive/archive_io.dart';
import 'package:xml/xml.dart';

/// A footnote or endnote, read from the book to show over the page instead of
/// jumping to it (PR-7, backlog R4.4).
class Footnote {
  const Footnote(this.text);

  /// Plain text, with paragraphs separated by a blank line.
  final String text;

  @override
  String toString() => 'Footnote($text)';
}

const _noteTypes = {'footnote', 'endnote', 'rearnote', 'note', 'annotation'};
const _noteRoles = {'doc-footnote', 'doc-endnote', 'doc-rearnote'};
const _blocks = {
  'p',
  'li',
  'aside',
  'div',
  'dd',
  'dt',
  'section',
  'blockquote',
  'td',
  'footer',
  'body',
};
const _backlinkText = {'↩', '↩︎', '↑', '^', 'back', 'return', '⮐'};
const _longest = 4000;

/// A note marker as printed in the text: "1", "[12]", "*", "†", "a", "iv".
final _marker = RegExp(
  r'^[\[\(]?([0-9]{1,4}|[a-z]|[ivxlc]{1,6}|[*†‡§¶#]{1,3})[\]\)]?\.?$',
  caseSensitive: false,
);

Iterable<String> _tokens(XmlElement element, String local, {String? prefix}) =>
    element.attributes
        .where(
          (a) =>
              a.name.local == local &&
              (prefix == null
                  ? a.name.prefix == null
                  : a.name.prefix == prefix),
        )
        .expand((a) => a.value.split(RegExp(r'\s+')));

bool _says(XmlElement element, Set<String> types, Set<String> roles) =>
    _tokens(element, 'type', prefix: 'epub').any(types.contains) ||
    _tokens(element, 'role').any(roles.contains);

String _fragmentOf(String href) {
  final at = href.indexOf('#');
  return at < 0 ? '' : Uri.decodeComponent(href.substring(at + 1));
}

String _pathOf(String href) {
  final at = href.indexOf('#');
  return Uri.decodeFull(at < 0 ? href : href.substring(0, at));
}

String _basename(String path) => path.split('/').last;

/// Text of [node] with paragraph breaks, without links back to the text.
String _text(XmlNode node) {
  final out = StringBuffer();
  void walk(XmlNode node) {
    if (node is XmlText || node is XmlCDATA) {
      out.write(node.value);
    } else if (node is XmlElement) {
      final name = node.name.local.toLowerCase();
      final words = node.innerText.trim().toLowerCase();
      final backlink =
          name == 'a' &&
          (_says(node, {'backlink'}, {'doc-backlink'}) ||
              _backlinkText.contains(words));
      if (backlink) return;
      if (name == 'br') {
        out.write('\n');
        return;
      }
      final block = _blocks.contains(name) || name == 'h1' || name == 'h2';
      if (block) out.write('\n\n');
      node.children.forEach(walk);
      if (block) out.write('\n\n');
    }
  }

  walk(node);
  return out
      .toString()
      .split(RegExp(r'\n\s*\n'))
      .map((p) => p.replaceAll(RegExp(r'\s+'), ' ').trim())
      .where((p) => p.isNotEmpty)
      .join('\n\n');
}

XmlDocument? _parse(String xhtml) {
  try {
    return XmlDocument.parse(
      xhtml,
      entityMapping: const XmlDefaultEntityMapping.html5(),
    );
  } catch (_) {
    return null;
  }
}

/// The note [targetHref] points to, when it is one, from the target
/// document's XHTML and, when known, the document the link was in.
///
/// A link is a note when the target says so (`epub:type="footnote"`,
/// `endnote`, `rearnote`, `role="doc-footnote"`, …), when the link says so
/// (`epub:type="noteref"`, `role="doc-noteref"`), or, for EPUB 2 books, when
/// the link is a marker such as "1", "[2]" or "*" and the target is short.
Footnote? footnoteIn({
  required String target,
  required String targetHref,
  String? source,
}) {
  final id = _fragmentOf(targetHref);
  if (id.isEmpty) return null;
  final doc = _parse(target);
  if (doc == null) return null;
  final element = doc.descendantElements
      .where((e) => e.getAttribute('id') == id || e.getAttribute('name') == id)
      .firstOrNull;
  if (element == null) return null;

  var semantic = false;
  XmlElement? at = element;
  for (var i = 0; i < 4 && at != null; i++) {
    if (_says(at, _noteTypes, _noteRoles)) {
      semantic = true;
      break;
    }
    at = at.parentElement;
  }

  var noteref = false;
  var marker = false;
  final sourceDoc = source == null ? null : _parse(source);
  if (sourceDoc != null) {
    final file = _basename(_pathOf(targetHref));
    for (final link in sourceDoc.descendantElements) {
      if (link.name.local.toLowerCase() != 'a') continue;
      final href = link.getAttribute('href');
      if (href == null || _fragmentOf(href) != id) continue;
      final path = _pathOf(href);
      if (path.isNotEmpty && _basename(path) != file) continue;
      if (_says(link, {'noteref'}, {'doc-noteref'})) noteref = true;
      final words = link.innerText.trim();
      final raised =
          link.parentElement?.name.local.toLowerCase() == 'sup' ||
          link.descendantElements.any((e) => e.name.local == 'sup');
      if (_marker.hasMatch(words) || (raised && words.length <= 6)) {
        marker = true;
      }
    }
  }

  // The note's own block: a marker anchor's paragraph, a list item, an aside.
  XmlElement block = element;
  while (!_blocks.contains(block.name.local.toLowerCase()) &&
      block.parentElement != null) {
    block = block.parentElement!;
  }
  final text = _text(block);
  if (text.isEmpty || text.length > _longest) return null;
  if (semantic || noteref || (marker && text.length <= 1500)) {
    return Footnote(text);
  }
  return null;
}

/// Reads the note [targetHref] points to from the EPUB at [path], off the UI
/// thread. [sourceHref] is the document the link was in.
Future<Footnote?> readFootnote(
  String path, {
  required String targetHref,
  String? sourceHref,
}) => Isolate.run(() {
  InputFileStream? input;
  try {
    final stream = input = InputFileStream(path);
    final headers = ZipDirectory.read(stream).fileHeaders;
    String? read(String href) {
      final name = _pathOf(href);
      if (name.isEmpty) return null;
      final entry =
          headers.where((h) => h.filename == name).firstOrNull ??
          headers
              .where(
                (h) =>
                    h.filename.endsWith('/$name') ||
                    name.endsWith('/${h.filename}'),
              )
              .firstOrNull;
      if (entry == null || (entry.uncompressedSize ?? 0) > 8 * 1024 * 1024) {
        return null;
      }
      stream.position = entry.localHeaderOffset!;
      return utf8.decode(ZipFile(stream, entry).content, allowMalformed: true);
    }

    final target = read(targetHref);
    if (target == null) return null;
    final samePage =
        sourceHref != null && _pathOf(sourceHref) == _pathOf(targetHref);
    return footnoteIn(
      target: target,
      targetHref: targetHref,
      source: sourceHref == null
          ? null
          : samePage
          ? target
          : read(sourceHref),
    );
  } catch (_) {
    return null;
  } finally {
    input?.closeSync();
  }
});
