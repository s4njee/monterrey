// Does a book name a font of its own? (backlog B3.1) If it doesn't, "Book's
// own" is greyed out and reading continues in Literata. Mirrors
// web/src/reader/bookFonts.ts; the shared cases are design/book-fonts.json.
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';

/// Families that leave the choice to the device, and CSS keywords.
const _generic = {
  'serif', 'sans-serif', 'monospace', 'cursive', 'fantasy', 'math', 'emoji', //
  'fangsong', 'system-ui', '-apple-system', 'blinkmacsystemfont', 'ui-serif',
  'ui-sans-serif', 'ui-monospace', 'ui-rounded', 'inherit', 'initial', 'unset',
  'revert', 'revert-layer', 'default',
};
const _systemFonts = {
  'caption', 'icon', 'menu', 'message-box', 'small-caption', 'status-bar', //
};
const _namedSizes =
    'xx-small|x-small|small|medium|large|x-large|xx-large|xxx-large|smaller|larger';

/// A file in a book: its path, and its media type when known.
typedef BookResource = ({String href, String? type});

bool isFontResource(BookResource r) {
  final type = r.type ?? '';
  final path = r.href.split(RegExp('[?#]')).first;
  return RegExp(r'^font/', caseSensitive: false).hasMatch(type) ||
      RegExp('font|opentype', caseSensitive: false).hasMatch(type) ||
      RegExp(r'\.(ttf|otf|woff2?)$', caseSensitive: false).hasMatch(path);
}

/// Whether any of the families in a font-family value is named.
bool _named(String value) => value
    .replaceFirst(RegExp('!important', caseSensitive: false), '')
    .split(',')
    .any((part) {
      final family = part
          .trim()
          .replaceAll(RegExp(r'''^["']|["']$'''), '')
          .trim()
          .toLowerCase();
      return family.isNotEmpty &&
          !_generic.contains(family) &&
          !family.startsWith('var(');
    });

/// The families in a font shorthand: whatever follows its size (and line
/// height).
String _shorthandFamilies(String value) {
  final clean = value
      .replaceFirst(RegExp('!important', caseSensitive: false), '')
      .trim();
  if (_systemFonts.contains(clean.toLowerCase())) return '';
  final size = RegExp(
    '(?:^|\\s)(?:[\\d.]+[a-z%]*|$_namedSizes)(?:\\s*/\\s*\\S+)?\\s+(.+)\$',
    caseSensitive: false,
  ).firstMatch(clean);
  return size?.group(1) ?? '';
}

bool namesFont(List<String> stylesheets, List<BookResource> resources) {
  if (resources.any(isFontResource)) return true;
  final family = RegExp(r'font-family\s*:\s*([^;}]+)', caseSensitive: false);
  final shorthand = RegExp(
    r'(?<![-\w])font\s*:\s*([^;}]+)',
    caseSensitive: false,
  );
  for (final sheet in stylesheets) {
    final css = sheet.replaceAll(RegExp(r'/\*[\s\S]*?\*/'), '');
    if (RegExp('@font-face', caseSensitive: false).hasMatch(css)) return true;
    for (final m in family.allMatches(css)) {
      if (_named(m.group(1)!)) return true;
    }
    for (final m in shorthand.allMatches(css)) {
      if (_named(_shorthandFamilies(m.group(1)!))) return true;
    }
  }
  return false;
}

/// Reads an EPUB's stylesheets to see whether it names a font. Null when the
/// file can't be read, so Book's own stays available.
Future<bool?> epubNamesFont(File file) async {
  try {
    final input = InputFileStream(file.path);
    try {
      final archive = ZipDecoder().decodeBuffer(input);
      final files = [
        for (final f in archive.files)
          if (f.isFile) f,
      ];
      final resources = [for (final f in files) (href: f.name, type: null)];
      if (resources.any(isFontResource)) return true;
      final sheets = <String>[];
      for (final f
          in files
              .where((f) => f.name.toLowerCase().endsWith('.css'))
              .take(50)) {
        sheets.add(utf8.decode(f.content as List<int>, allowMalformed: true));
      }
      return namesFont(sheets, resources);
    } finally {
      await input.close();
    }
  } catch (_) {
    return null;
  }
}
