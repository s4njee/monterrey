// Fixed-layout EPUBs (backlog F1.2, R3.5): picture books, cookbooks and some
// manga, with pages at the publisher's size.
//
// Readium for Android fits each page to the width of its half of the screen
// (or all of it) and crops whatever is taller than the screen. Narrowing the
// reader to the pages' shape makes that fit the whole page, as the web and
// iOS do. The pages' size is in each one's viewport meta tag.
import 'dart:convert';
import 'dart:isolate';
import 'dart:ui' show Size;

import 'package:archive/archive_io.dart';

/// The width and height in a page's `<meta name="viewport">`, if it has one.
Size? viewportSize(String html) {
  for (final tag in RegExp(
    r'<meta\b[^>]*>',
    caseSensitive: false,
  ).allMatches(html).map((m) => m[0]!)) {
    if (!RegExp(
      r'''name\s*=\s*["']viewport["']''',
      caseSensitive: false,
    ).hasMatch(tag)) {
      continue;
    }
    final content = RegExp(
      r'''content\s*=\s*(["'])(.*?)\1''',
      caseSensitive: false,
    ).firstMatch(tag)?[2];
    if (content == null) return null;
    return _size(content);
  }
  return null;
}

/// "width=600, height=800", as in viewport tags and `rendition:viewport`.
Size? _size(String content) {
  double? value(String name) => double.tryParse(
    RegExp(
          '$name\\s*=\\s*([0-9.]+)',
          caseSensitive: false,
        ).firstMatch(content)?[1] ??
        '',
  );
  final width = value('width'), height = value('height');
  return width != null && height != null && width > 0 && height > 0
      ? Size(width, height)
      : null;
}

/// Horizontal padding on each side of a [view] that gives each of [columns]
/// pages a slot of the page's shape, so a page fitted to its slot's width is
/// no taller than the view.
double fixedPadding(Size view, Size? page, int columns) {
  if (page == null || view.height <= 0) return 0;
  final width = columns * view.height * page.width / page.height;
  return width >= view.width ? 0 : ((view.width - width) / 2).floorToDouble();
}

/// The size of the pages in the EPUB at [path]: the first in reading order
/// after the cover that says, or the package's `rendition:viewport`.
Future<Size?> fixedPageSize(String path) => Isolate.run(() {
  InputFileStream? input;
  try {
    final stream = input = InputFileStream(path);
    final entries = {
      for (final entry in ZipDirectory.read(stream).fileHeaders)
        entry.filename: entry,
    };
    String? read(String name) {
      final entry = entries[name];
      if (entry == null || (entry.uncompressedSize ?? 0) > 4 * 1024 * 1024) {
        return null;
      }
      stream.position = entry.localHeaderOffset!;
      return utf8.decode(ZipFile(stream, entry).content, allowMalformed: true);
    }

    final container = read('META-INF/container.xml') ?? '';
    final opfPath = RegExp(r'full-path\s*=\s*"([^"]+)"')
        .firstMatch(container)?[1];
    final opf = opfPath == null ? null : read(opfPath);
    if (opf == null) return null;
    final base = opfPath!.contains('/')
        ? opfPath.substring(0, opfPath.lastIndexOf('/') + 1)
        : '';
    final hrefs = <String, String>{};
    for (final item in RegExp(r'<item\b[^>]*>').allMatches(opf)) {
      final tag = item[0]!;
      final id = RegExp(r'\bid\s*=\s*"([^"]+)"').firstMatch(tag)?[1];
      final href = RegExp(r'\bhref\s*=\s*"([^"]+)"').firstMatch(tag)?[1];
      if (id != null && href != null) hrefs[id] = Uri.decodeFull(href);
    }
    final spine = [
      for (final ref in RegExp(r'<itemref\b[^>]*>').allMatches(opf))
        ?RegExp(r'idref\s*=\s*"([^"]+)"').firstMatch(ref[0]!)?[1],
    ];
    // The cover can be a different shape; the pages after it are the book's.
    for (final id in [...spine.skip(1).take(3), ...spine.take(1)]) {
      final href = hrefs[id];
      final page = href == null
          ? null
          : read(Uri.parse(base).resolve(href).path);
      final size = page == null ? null : viewportSize(page);
      if (size != null) return size;
    }
    final viewport = RegExp(
      r'''property\s*=\s*"rendition:viewport"[^>]*>([^<]+)<''',
    ).firstMatch(opf)?[1];
    return viewport == null ? null : _size(viewport);
  } catch (_) {
    return null;
  } finally {
    input?.closeSync();
  }
});
