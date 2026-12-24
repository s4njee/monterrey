// Reads a book file on this device the way the server does (backlog B11.3), so
// it can be opened without one: its title and people, its contents, how many
// pages it has and where they are. The positions of an EPUB are counted as the
// server counts them, so a place kept here is the same place once uploaded.
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:unrar/unrar.dart';
import 'package:xml/xml.dart';

import '../reader/comic_source.dart';
import '../reader/epub_check.dart';
import 'api.dart';
import 'models.dart';

/// The names of files the app opens by itself.
const openableFiles = {'epub', 'pdf', 'cbz', 'cbr'};

/// A book read from a file: [json] is what the server would say of it, with
/// what a download keeps beside it. [repacked] is the CBZ a CBR became.
///
/// [unsure] is a PDF whose pages couldn't be counted, or that may need a
/// password: the reader's own library is to be asked before it's kept.
typedef BookFile = ({
  Json json,
  bool unsure,
  String format,
  Uint8List? cover,
  String? repacked,
});

const _damaged = AppError(
  'This file could not be opened. It may be damaged, or not a book.',
);
const lockedBook = AppError(
  'This file is locked with a password, so Cafe can’t open it.',
);
const _locked = AppError(
  "This book is protected by DRM, and Cafe doesn't open protected books.",
);

/// Reads the file at [path], called [name] where it came from. A CBR is
/// repacked as a CBZ in [workspace], since the reader opens those.
Future<BookFile> readBookFile(
  String path,
  String name, {
  required String workspace,
}) => Isolate.run(() => readBookFileSync(path, name, workspace));

BookFile readBookFileSync(String path, String name, String workspace) {
  final title = _nameTitle(name);
  final extension = name.contains('.')
      ? name.split('.').last.toLowerCase()
      : '';
  final head = _head(path);
  bool starts(List<int> bytes) =>
      head.length >= bytes.length &&
      Iterable<int>.generate(bytes.length).every((i) => head[i] == bytes[i]);
  try {
    // Some start a little way into the file, and readers allow it.
    if (latin1.decode(head).contains('%PDF-')) return _pdf(path, title);
    if (starts(const [0x52, 0x61, 0x72, 0x21, 0x1a, 0x07])) {
      final cbz = _repack(path, workspace);
      return _comic(cbz, title, repacked: cbz);
    }
    if (starts(const [0x50, 0x4b])) {
      // By what's inside: an email or a browser may have renamed it.
      return _zip(path, (zip) {
        if (zip.has('META-INF/container.xml')) {
          if (protectedSync(path)) throw _locked;
          return _epub(zip, title);
        }
        if (extension == 'epub') throw _damaged;
        return _comicFrom(zip, title, null);
      });
    }
  } on AppError {
    rethrow;
  } on UnrarException catch (error) {
    throw switch (error.errorCode) {
      UnrarExtractor.ERAR_MISSING_PASSWORD ||
      UnrarExtractor.ERAR_BAD_PASSWORD => lockedBook,
      _ => _damaged,
    };
  } on FileSystemException {
    throw const AppError(
      'This file could not be read. Check that this device has free space, '
      'then try again.',
    );
  } catch (_) {
    throw _damaged;
  }
  throw AppError(
    extension.isEmpty || openableFiles.contains(extension)
        ? _damaged.message
        : 'Cafe opens EPUB, PDF, CBZ and CBR files on this device, not '
              '${extension.toUpperCase()}.',
  );
}

Uint8List _head(String path) {
  final file = File(path).openSync();
  try {
    return file.readSync(1024);
  } finally {
    file.closeSync();
  }
}

/// A title from a file's name: "The_Time_Machine.epub" is The Time Machine.
String _nameTitle(String name) {
  final base = name.split(RegExp(r'[/\\]')).last;
  final dot = base.lastIndexOf('.');
  final title = (dot > 0 ? base.substring(0, dot) : base)
      .replaceAll('_', ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  return title.isEmpty ? 'Untitled' : title;
}

// --- ZIP ----------------------------------------------------------------------

/// An open ZIP, by its directory: entries are only read when asked for.
class _Zip {
  _Zip(this._input)
    : entries = {
        for (final header in ZipDirectory.read(_input).fileHeaders)
          header.filename.replaceAll('\\', '/'): header,
      };

  final InputFileStream _input;
  final Map<String, ZipFileHeader> entries;

  /// Nothing larger is taken into memory: a small file can unpack to one.
  static const most = 80 * 1024 * 1024;

  String? _find(String name) {
    if (entries.containsKey(name)) return name;
    final lower = name.toLowerCase();
    return entries.keys.where((n) => n.toLowerCase() == lower).firstOrNull;
  }

  bool has(String name) => _find(name) != null;
  int packed(String name) => entries[_find(name)]?.compressedSize ?? 0;

  Uint8List? read(String? name) {
    final entry = name == null ? null : entries[_find(name)];
    if (entry == null || (entry.uncompressedSize ?? 0) > most) return null;
    if (entry.generalPurposeBitFlag & 1 != 0) throw lockedBook;
    _input.position = entry.localHeaderOffset!;
    final data = ZipFile(_input, entry).content;
    return data is Uint8List ? data : Uint8List.fromList(data);
  }

  void copy(String name, RandomAccessFile out) {
    final entry = entries[_find(name)];
    if (entry == null) {
      throw const AppError('This book’s recording is missing.');
    }
    if (entry.compressionMethod != ZipFile.zipCompressionStore) {
      final data = read(name);
      if (data == null) {
        throw const AppError('This book’s recording is too large to play.');
      }
      out.writeFromSync(data);
      return;
    }
    if (entry.generalPurposeBitFlag & 1 != 0) throw lockedBook;
    _input.position = entry.localHeaderOffset!;
    final raw = ZipFile(_input, entry).rawContent!;
    while (!raw.isEOS) {
      out.writeFromSync(raw.readBytes(min(1 << 20, raw.length)).toUint8List());
    }
  }

  String? text(String? name) {
    final data = read(name);
    if (data == null) return null;
    if (data.length >= 2 &&
        ((data[0] == 0xff && data[1] == 0xfe) ||
            (data[0] == 0xfe && data[1] == 0xff))) {
      final little = data[0] == 0xff;
      return String.fromCharCodes([
        for (var i = 2; i + 1 < data.length; i += 2)
          little ? data[i] | data[i + 1] << 8 : data[i] << 8 | data[i + 1],
      ]);
    }
    final text = utf8.decode(data, allowMalformed: true);
    return text.startsWith('\uFEFF') ? text.substring(1) : text;
  }

  XmlDocument? xml(String? name) {
    final source = text(name);
    if (source == null) return null;
    try {
      return XmlDocument.parse(
        source,
        entityMapping: const XmlDefaultEntityMapping.html5(),
      );
    } on XmlException {
      return null;
    }
  }
}

T _zip<T>(String path, T Function(_Zip) use) {
  final input = InputFileStream(path);
  try {
    return use(_Zip(input));
  } finally {
    input.closeSync();
  }
}

extension on XmlNode {
  /// Elements of this name whatever their prefix, which books get wrong.
  Iterable<XmlElement> named(String name) =>
      descendants.whereType<XmlElement>().where((e) => e.localName == name);
  Iterable<XmlElement> childrenNamed(String name) =>
      childElements.where((e) => e.localName == name);
}

extension on XmlElement {
  String? attribute(String name) => attributes
      .where((a) => a.name.local == name)
      .map((a) => a.value)
      .firstOrNull;
  String get words => innerText.replaceAll(RegExp(r'\s+'), ' ').trim();
}

// --- EPUB ---------------------------------------------------------------------

/// Readium's positions: one for each 1024 bytes of a file as it is in the ZIP.
const _positionBytes = 1024;

BookFile _epub(_Zip zip, String fallback) {
  final root = zip
      .xml('META-INF/container.xml')
      ?.named('rootfile')
      .firstOrNull
      ?.attribute('full-path');
  final package = zip.xml(root)?.rootElement;
  if (root == null || package == null) throw _damaged;
  final folder = root.contains('/')
      ? root.substring(0, root.lastIndexOf('/') + 1)
      : '';

  final items = {
    for (final item in package.named('item')) ?item.attribute('id'): item,
  };
  String? pathOf(XmlElement? item) {
    final href = item?.attribute('href');
    return href == null ? null : _resolve(folder, href).$1;
  }

  final metadata = package.named('metadata').firstOrNull ?? package;
  final refined = <String, Map<String, String>>{};
  final properties = <String, String>{};
  for (final meta in metadata.named('meta')) {
    final property = meta.attribute('property');
    if (property != null) {
      final name = property.split(':').last;
      final of = meta.attribute('refines');
      if (of == null) {
        properties.putIfAbsent(property, () => meta.words);
      } else {
        (refined[of.replaceFirst('#', '')] ??= {}).putIfAbsent(
          name,
          () => meta.words,
        );
      }
    } else if (meta.attribute('name') case final name?) {
      properties.putIfAbsent(name, () => meta.attribute('content') ?? '');
    }
  }
  String? first(String name) => metadata
      .named(name)
      .map((e) => e.words)
      .where((text) => text.isNotEmpty)
      .firstOrNull;

  final titles = metadata.named('title').toList();
  String kind(XmlElement e) =>
      refined[e.attribute('id') ?? '']?['title-type'] ?? '';
  final title =
      (titles.where((e) => kind(e) == 'main').firstOrNull ?? titles.firstOrNull)
          ?.words;
  final subtitle = titles
      .where((e) => kind(e) == 'subtitle')
      .firstOrNull
      ?.words;
  final authors = [
    for (final creator in metadata.named('creator'))
      if ((creator.attribute('role') ??
              refined[creator.attribute('id') ?? '']?['role'] ??
              'aut') ==
          'aut')
        if (creator.words.isNotEmpty) creator.words,
  ];

  var series = properties['calibre:series'] ?? '';
  var index = double.tryParse(properties['calibre:series_index'] ?? '');
  for (final meta in metadata.named('meta')) {
    if (meta.attribute('property') != 'belongs-to-collection') continue;
    final about = refined[meta.attribute('id') ?? ''] ?? const {};
    if (about['collection-type'] == 'set') continue;
    series = meta.words;
    index = double.tryParse(about['group-position'] ?? '');
    break;
  }

  final version = double.tryParse(package.attribute('version') ?? '') ?? 2;
  final options =
      zip.xml('META-INF/com.apple.ibooks.display-options.xml') ??
      zip.xml('META-INF/com.kobobooks.display-options.xml');
  final fixed = version < 3
      ? options
                ?.named('option')
                .any(
                  (o) =>
                      o.attribute('name') == 'fixed-layout' &&
                      o.words == 'true',
                ) ??
            false
      : properties['rendition:layout'] == 'pre-paginated' &&
            properties['rendition:flow'] != 'scrolled-continuous';

  final spine = package.named('spine').firstOrNull;
  if (spine == null) throw _damaged;
  final positions = <Json>[];
  final starts = <String, int>{};
  final counts = <String, int>{};
  final places = <String, Map<String, double>>{};
  var words = 0;
  for (final ref in spine.named('itemref')) {
    if (ref.attribute('linear') == 'no') continue;
    final item = items[ref.attribute('idref')];
    final path = pathOf(item);
    if (path == null) continue;
    final count = fixed
        ? 1
        : max(1, (zip.packed(path) / _positionBytes).ceil());
    starts.putIfAbsent(path, () => positions.length + 1);
    counts.putIfAbsent(path, () => count);
    final href = Uri(path: path).toString();
    for (var i = 0; i < count; i++) {
      positions.add({
        'href': href,
        'type': item?.attribute('media-type') ?? 'application/xhtml+xml',
        'locations': {
          'progression': i / count,
          'position': positions.length + 1,
        },
      });
    }
    if (zip.text(path) case final text?) {
      words += _countWords(text);
      places[path] = {
        for (final match in _ids.allMatches(text).toList().reversed)
          match.group(1)!: match.start / text.length,
      };
    }
  }
  if (positions.isEmpty) throw _damaged;
  for (final position in positions) {
    final locations = position['locations'] as Json;
    locations['totalProgression'] =
        ((locations['position'] as int) - 1) / positions.length;
  }

  final entries = _contentsOf(zip, package, items, folder);
  int? start(_Entry entry) {
    final at = starts[entry.path];
    if (at == null) return null;
    final count = counts[entry.path]!;
    final into = places[entry.path]?[entry.fragment] ?? 0;
    return at + min((into * count).toInt(), count - 1);
  }

  XmlElement? coverItem = items.values
      .where(
        (item) => (item.attribute('properties') ?? '')
            .split(' ')
            .contains('cover-image'),
      )
      .firstOrNull;
  coverItem ??= items[properties['cover'] ?? ''];
  // With none named, the first picture on the first page, as on the server.
  final cover =
      _picture(zip.read(pathOf(coverItem))) ??
      _picture(zip.read(_firstPicture(zip, starts.keys.first)));
  final published = RegExp(r'\d{4}').firstMatch(first('date') ?? '')?.group(0);
  return (
    json: {
      'format': 'epub',
      'title': title == null || title.isEmpty ? fallback : title,
      if (subtitle != null && subtitle.isNotEmpty) 'subtitle': subtitle,
      'authors': authors,
      if (series.isNotEmpty) 'series': series,
      if (series.isNotEmpty && index != null) 'seriesIndex': index,
      'description': _plainText(first('description') ?? ''),
      'publisher': first('publisher') ?? '',
      'language': first('language') ?? '',
      if (published != null) 'year': int.parse(published),
      'readingDirection': spine.attribute('page-progression-direction') == 'rtl'
          ? 'rtl'
          : 'ltr',
      if (fixed) 'layout': 'fixed',
      'pageCount': positions.length,
      'wordCount': words,
      'contents': _chapters(entries, start, positions.length + 1),
      'localPositions': positions,
    },
    format: 'epub',
    cover: cover,
    unsure: false,
    repacked: null,
  );
}

/// The recording that came with an EPUB (B15.6): the SMIL file of each chapter
/// that has one, in reading order. Empty for a book without, or one that can't
/// be read.
Future<Map<String, String>> epubNarration(String path) => Isolate.run(() {
  try {
    return _zip(path, (zip) {
      final root = zip
          .xml('META-INF/container.xml')
          ?.named('rootfile')
          .firstOrNull
          ?.attribute('full-path');
      final text = zip.text(root) ?? '';
      // Most books have none, and need no more reading.
      if (!text.contains('media-overlay')) return const <String, String>{};
      final package = zip.xml(root)?.rootElement;
      if (package == null) return const <String, String>{};
      final folder = root!.substring(0, root.lastIndexOf('/') + 1);
      final items = {
        for (final item in package.named('item')) ?item.attribute('id'): item,
      };
      String? pathOf(String? id) => switch (items[id]?.attribute('href')) {
        final href? => _resolve(folder, href).$1,
        null => null,
      };
      return {
        for (final ref in package.named('itemref'))
          if ((
                pathOf(ref.attribute('idref')),
                pathOf(
                  items[ref.attribute('idref')]?.attribute('media-overlay'),
                ),
              )
              case (final chapter?, final smil?))
            chapter: smil,
      };
    });
  } on Object {
    return const {};
  }
});

/// A file inside an EPUB, as text.
Future<String?> epubText(String path, String name) =>
    Isolate.run(() => _zip(path, (zip) => zip.text(name)));

/// Writes a file inside an EPUB to [to]. Sound is usually stored as it is, and
/// is copied a part at a time however long it is.
void extractFromEpub(String path, String name, String to) => _zip(path, (zip) {
  final out = File(to).openSync(mode: FileMode.write);
  try {
    zip.copy(name, out);
  } finally {
    out.closeSync();
  }
});

/// [data] if it's a picture Flutter draws; an SVG isn't.
Uint8List? _picture(Uint8List? data) =>
    data == null || imageSize(data).$1 == 0 ? null : data;

final _pictures = RegExp(
  '''<img[^>]+src\\s*=\\s*["']([^"']+)["']|'''
  '''<image[^>]+(?:xlink:)?href\\s*=\\s*["']([^"']+)["']''',
  caseSensitive: false,
);

String? _firstPicture(_Zip zip, String page) {
  final found = _pictures.firstMatch(zip.text(page) ?? '');
  final ref = found?.group(1) ?? found?.group(2);
  if (ref == null) return null;
  final slash = page.lastIndexOf('/');
  return _resolve(page.substring(0, slash + 1), ref).$1;
}

final _ids = RegExp('''\\sid\\s*=\\s*["']([^"']+)["']''');
final _unseen = RegExp(
  r'<(script|style|head)\b.*?</(script|style|head)>',
  caseSensitive: false,
  dotAll: true,
);
final _tags = RegExp(r'<[^>]*>', dotAll: true);
final _ideographs = RegExp(
  r'[\p{Script=Han}\p{Script=Hiragana}\p{Script=Katakana}\p{Script=Hangul}]',
  unicode: true,
);

int _countWords(String html) {
  final text = html
      .replaceAll(_unseen, ' ')
      .replaceAll(_tags, ' ')
      .replaceAll('&nbsp;', ' ')
      .replaceAll('&#160;', ' ');
  var count = 0;
  for (final word in text.split(RegExp(r'\s+'))) {
    if (word.isEmpty) continue;
    final ideographs = _ideographs.allMatches(word).length;
    count += max(1, ideographs);
  }
  return count;
}

String _plainText(String html) => XmlDefaultEntityMapping.html5()
    .decode(
      html
          .replaceAll(RegExp(r'</?(p|br|div|li)\b[^>]*>'), '\n')
          .replaceAll(_tags, ' '),
    )
    .replaceAll(RegExp(r'[ \t]+'), ' ')
    .replaceAll(RegExp(r'\s*\n\s*'), '\n\n')
    .trim();

/// The path in the ZIP that [href] in a file of [folder] leads to, and its
/// fragment.
(String, String) _resolve(String folder, String href) {
  final hash = href.indexOf('#');
  final file = hash < 0 ? href : href.substring(0, hash);
  String plain(String text) {
    try {
      return Uri.decodeComponent(text);
    } on ArgumentError {
      return text; // a bare % in a name
    }
  }

  final parts = <String>[];
  for (final part in '$folder${plain(file)}'.split('/')) {
    if (part == '..') {
      if (parts.isNotEmpty) parts.removeLast();
    } else if (part.isNotEmpty && part != '.') {
      parts.add(part);
    }
  }
  return (parts.join('/'), hash < 0 ? '' : plain(href.substring(hash + 1)));
}

class _Entry {
  _Entry(this.title, this.path, this.fragment, this.children);
  final String title;
  final String path;
  final String fragment;
  final List<_Entry> children;
  String get href =>
      Uri(path: path, fragment: fragment.isEmpty ? null : fragment).toString();
}

/// The contents: an EPUB 3's navigation document, else the NCX.
List<_Entry> _contentsOf(
  _Zip zip,
  XmlElement package,
  Map<String, XmlElement> items,
  String folder,
) {
  String base(String path) =>
      path.contains('/') ? path.substring(0, path.lastIndexOf('/') + 1) : '';
  final nav = items.values
      .where(
        (item) =>
            (item.attribute('properties') ?? '').split(' ').contains('nav'),
      )
      .firstOrNull
      ?.attribute('href');
  if (nav != null) {
    final path = _resolve(folder, nav).$1;
    final navs = zip.xml(path)?.named('nav').toList() ?? const [];
    final toc =
        navs
            .where(
              (n) => (n.attribute('type') ?? '').split(' ').contains('toc'),
            )
            .firstOrNull ??
        navs.firstOrNull;
    List<_Entry> walk(XmlElement? list) => [
      for (final row in list?.childrenNamed('li') ?? const <XmlElement>[])
        if ((row.childrenNamed('a').firstOrNull ??
                row.childrenNamed('span').firstOrNull)
            case final label?)
          () {
            final children = walk(row.childrenNamed('ol').firstOrNull);
            final href = label.attribute('href');
            final (file, fragment) = href == null
                ? ('', '')
                : _resolve(href.startsWith('#') ? path : base(path), href);
            return _Entry(label.words, file, fragment, children);
          }(),
    ];
    final entries = walk(toc?.named('ol').firstOrNull);
    if (entries.isNotEmpty) return entries;
  }
  final ncx =
      items[package.named('spine').firstOrNull?.attribute('toc') ?? ''] ??
      items.values
          .where((i) => i.attribute('media-type') == 'application/x-dtbncx+xml')
          .firstOrNull;
  final href = ncx?.attribute('href');
  if (href == null) return const [];
  final path = _resolve(folder, href).$1;
  List<_Entry> walk(XmlElement parent) => [
    for (final point in parent.childrenNamed('navPoint'))
      () {
        final (file, fragment) = _resolve(
          base(path),
          point.childrenNamed('content').firstOrNull?.attribute('src') ?? '',
        );
        return _Entry(
          point.childrenNamed('navLabel').firstOrNull?.words ?? '',
          file,
          fragment,
          walk(point),
        );
      }(),
  ];
  final map = zip.xml(path)?.named('navMap').firstOrNull;
  return map == null ? const [] : walk(map);
}

/// Lists contents as the server does (httpapi/books.go contents): two levels,
/// with an entry that wraps most of the book opened up.
List<Json> _chapters(
  List<_Entry> entries,
  int? Function(_Entry) start,
  int end,
) {
  var top = entries;
  for (var i = 0; i < top.length; i++) {
    final at = start(top[i]);
    if (at == null || top[i].children.length < 2) continue;
    final next =
        top.skip(i + 1).map(start).nonNulls.where((p) => p > at).firstOrNull ??
        end;
    if (next - at > (end - 1) / 2) {
      top = [...top.take(i), ...top[i].children, ...top.skip(i + 1)];
      break;
    }
  }
  final flat = <Json>[];
  void walk(List<_Entry> entries, int level) {
    for (final entry in entries) {
      final at = start(entry);
      if (at == null) continue;
      flat.add({
        'title': entry.title,
        'href': entry.href,
        'level': level,
        'startPosition': at,
      });
      if (level < 1) walk(entry.children, level + 1);
    }
  }

  walk(top, 0);
  return _measured(flat, end);
}

List<Json> _measured(List<Json> flat, int end) {
  for (var i = 0; i < flat.length; i++) {
    final at = flat[i]['startPosition'] as int;
    final next =
        flat
                .skip(i + 1)
                .where(
                  (e) =>
                      (e['level'] as int) <= (flat[i]['level'] as int) &&
                      (e['startPosition'] as int) > at,
                )
                .firstOrNull?['startPosition']
            as int? ??
        end;
    flat[i]['pages'] = max(next - at, 0);
  }
  return flat;
}

// --- Comics -------------------------------------------------------------------

/// The most a CBR may unpack to.
const _mostComic = 4 * 1024 * 1024 * 1024;

/// Unpacks a RAR and packs its pages again as a ZIP, as they are.
String _repack(String path, String workspace) {
  final rar = UnrarExtractor();
  final size = rar
      .listFiles(path)
      .fold<int>(0, (sum, entry) => sum + entry.size);
  if (size > _mostComic) {
    throw const AppError('This comic is too large to open on this device.');
  }
  final folder = Directory('$workspace/pages')..createSync(recursive: true);
  try {
    rar.extractAll(path, folder.path);
    final out = '$workspace/comic.cbz';
    final zip = ZipFileEncoder()..create(out, level: ZipFileEncoder.STORE);
    for (final entry in folder.listSync(recursive: true, followLinks: false)) {
      if (entry is! File) continue;
      final name = entry.path
          .substring(folder.path.length + 1)
          .replaceAll('\\', '/');
      if (!isComicPage(name) &&
          name.split('/').last.toLowerCase() != 'comicinfo.xml') {
        continue;
      }
      zip.addArchiveFile(
        ArchiveFile.noCompress(
          name,
          entry.lengthSync(),
          entry.readAsBytesSync(),
        ),
      );
    }
    zip.closeSync();
    return out;
  } finally {
    folder.deleteSync(recursive: true);
  }
}

BookFile _comic(String path, String title, {String? repacked}) =>
    _zip(path, (zip) => _comicFrom(zip, title, repacked));

BookFile _comicFrom(_Zip zip, String fallback, String? repacked) {
  final names = zip.entries.keys.where(isComicPage).toList()
    ..sort(compareComicEntries);
  if (names.isEmpty) {
    throw const AppError('There are no pages to read in this file.');
  }
  final info = zip
      .xml(
        zip.entries.keys
            .where((n) => n.split('/').last.toLowerCase() == 'comicinfo.xml')
            .firstOrNull,
      )
      ?.rootElement;
  String of(String name) => info?.childrenNamed(name).firstOrNull?.words ?? '';
  List<String> list(String name) => [
    for (final part in of(name).split(','))
      if (part.trim().isNotEmpty) part.trim(),
  ];

  final pages = <Json>[];
  for (final (index, name) in names.indexed) {
    final (width, height) = imageSize(zip.read(name) ?? Uint8List(0));
    pages.add({
      'index': index,
      'href': name,
      'width': width,
      'height': height,
      'spread': width > height,
    });
  }
  var cover = 0;
  final chapters = <Json>[];
  for (final page in info?.named('Page') ?? const <XmlElement>[]) {
    final image = int.tryParse(page.attribute('Image') ?? '') ?? -1;
    if (image < 0 || image >= names.length) continue;
    if (page.attribute('Type') == 'FrontCover') cover = image;
    final bookmark = page.attribute('Bookmark') ?? '';
    if (bookmark.isEmpty) continue;
    chapters.add({
      'title': bookmark,
      'href': names[image],
      'level': 0,
      'startPosition': image + 1,
    });
  }
  chapters.sort(
    (a, b) => (a['startPosition'] as int) - (b['startPosition'] as int),
  );
  final series = of('Series');
  final number = double.tryParse(of('Number'));
  final titled = of('Title');
  final credits = {
    for (final (key, tag) in const [
      ('writers', 'Writer'),
      ('pencillers', 'Penciller'),
      ('inkers', 'Inker'),
      ('colorists', 'Colorist'),
      ('letterers', 'Letterer'),
      ('coverArtists', 'CoverArtist'),
      ('editors', 'Editor'),
      ('translators', 'Translator'),
      ('characters', 'Characters'),
      ('teams', 'Teams'),
      ('locations', 'Locations'),
      ('storyArcs', 'StoryArc'),
      ('genres', 'Genre'),
      ('tags', 'Tags'),
    ])
      if (list(tag) case final names when names.isNotEmpty) key: names,
  };
  final year = int.tryParse(of('Year')) ?? 0;
  final month = int.tryParse(of('Month')) ?? 0;
  return (
    json: {
      'format': 'cbz',
      'title': titled.isNotEmpty ? titled : fallback,
      'authors': {...list('Writer'), ...list('Penciller')}.toList(),
      if (series.isNotEmpty) 'series': series,
      if (series.isNotEmpty && number != null) 'seriesIndex': number,
      'description': of('Summary'),
      'publisher': of('Publisher'),
      if (year > 0) 'year': year,
      if (month > 0 && month <= 12) 'month': month,
      'readingDirection': of('Manga').toLowerCase() == 'yesandrighttoleft'
          ? 'rtl'
          : 'ltr',
      if (credits.isNotEmpty) 'credits': credits,
      'pageCount': names.length,
      'contents': _measured(chapters, names.length + 1),
      'localComicPages': pages,
    },
    format: 'cbz',
    cover: _picture(zip.read(names[cover])),
    unsure: false,
    repacked: repacked,
  );
}

/// The size of a picture from its first bytes, or (0, 0) for a format that
/// doesn't say so simply.
(int, int) imageSize(Uint8List data) {
  final view = ByteData.sublistView(data);
  bool at(int offset, String text) =>
      data.length >= offset + text.length &&
      latin1.decode(data.sublist(offset, offset + text.length)) == text;
  if (at(1, 'PNG') && data.length >= 24) {
    return (view.getUint32(16), view.getUint32(20));
  }
  if (at(0, 'GIF8') && data.length >= 10) {
    return (view.getUint16(6, Endian.little), view.getUint16(8, Endian.little));
  }
  if (at(0, 'BM') && data.length >= 26) {
    return (
      view.getInt32(18, Endian.little).abs(),
      view.getInt32(22, Endian.little).abs(),
    );
  }
  if (at(0, 'RIFF') && at(8, 'WEBP') && data.length >= 30) {
    if (at(12, 'VP8X')) {
      int three(int i) => data[i] | data[i + 1] << 8 | data[i + 2] << 16;
      return (three(24) + 1, three(27) + 1);
    }
    if (at(12, 'VP8L')) {
      final bits = view.getUint32(21, Endian.little);
      return ((bits & 0x3fff) + 1, ((bits >> 14) & 0x3fff) + 1);
    }
    return (
      view.getUint16(26, Endian.little) & 0x3fff,
      view.getUint16(28, Endian.little) & 0x3fff,
    );
  }
  if (data.length > 4 && data[0] == 0xff && data[1] == 0xd8) {
    var i = 2;
    while (i + 9 < data.length) {
      if (data[i] != 0xff) {
        i++;
        continue;
      }
      final marker = data[i + 1];
      if (marker == 0xff) {
        i++;
      } else if (marker == 0x01 || (marker >= 0xd0 && marker <= 0xd8)) {
        i += 2;
      } else if (marker >= 0xc0 &&
          marker <= 0xcf &&
          marker != 0xc4 &&
          marker != 0xc8 &&
          marker != 0xcc) {
        return (view.getUint16(i + 7), view.getUint16(i + 5));
      } else {
        i += 2 + view.getUint16(i + 2);
      }
    }
  }
  return (0, 0);
}

// --- PDF ----------------------------------------------------------------------

BookFile _pdf(String path, String title) {
  final facts = PdfFacts.of(File(path).readAsBytesSync());
  return (
    unsure: facts.pages == 0 || facts.encrypted,
    json: {
      'format': 'pdf',
      'title': facts.title.isEmpty ? title : facts.title,
      'authors': [if (facts.author.isNotEmpty) facts.author],
      'readingDirection': 'ltr',
      'pageCount': facts.pages,
      'contents': const <Json>[],
    },
    format: 'pdf',
    cover: null,
    repacked: null,
  );
}

/// What little is needed of a PDF, without drawing it.
class PdfFacts {
  const PdfFacts(this.pages, this.title, this.author, this.encrypted);

  factory PdfFacts.of(Uint8List data) {
    final source = latin1.decode(data);
    // The objects as they are, then those packed into object streams.
    final texts = [source];
    final streams = RegExp(r'/Type\s*/ObjStm\b');
    for (final match in streams.allMatches(source)) {
      final from = source.lastIndexOf('obj', match.start);
      final keyword = source.indexOf('stream', match.end);
      if (from < 0 || keyword < 0) continue;
      final head = source.substring(from, keyword);
      if (!head.contains('FlateDecode')) continue;
      var start = keyword + 'stream'.length;
      if (start < data.length && data[start] == 13) start++;
      if (start < data.length && data[start] == 10) start++;
      final end = source.indexOf('endstream', start);
      if (end < 0) continue;
      try {
        texts.add(latin1.decode(_inflate(data, start, end)));
      } catch (_) {
        // Encrypted, or damaged: the rest may still say.
      }
    }
    var pages = 0;
    for (final text in texts) {
      for (final match in RegExp(r'/Type\s*/Pages\b').allMatches(text)) {
        // The root of the page tree counts every page.
        final count = RegExp(r'/Count\s+(\d+)')
            .firstMatch(_dictionaryAround(text, match.start));
        pages = max(pages, int.tryParse(count?.group(1) ?? '') ?? 0);
      }
    }
    final encrypted = RegExp(r'/Encrypt\s+\d+\s+\d+\s+R|/Encrypt\s*<<')
        .hasMatch(source);
    var title = '';
    var author = '';
    final info = RegExp(r'/Info\s+(\d+)\s+(\d+)\s+R')
        .allMatches(source)
        .lastOrNull;
    if (info != null && !encrypted) {
      final object = RegExp(
        '(?:^|[\\r\\n\\s])${info.group(1)}\\s+${info.group(2)}\\s+obj\\b',
      ).allMatches(source).lastOrNull;
      if (object != null) {
        final end = source.indexOf('endobj', object.end);
        final text = source.substring(
          object.end,
          end < 0 ? source.length : end,
        );
        title = _string(text, '/Title');
        author = _string(text, '/Author');
      }
    }
    return PdfFacts(pages, title, author, encrypted);
  }

  final int pages;
  final String title;
  final String author;

  /// Whether it opens without a password can't be told from here: many PDFs
  /// are encrypted only to limit printing.
  final bool encrypted;

  static Uint8List _inflate(Uint8List data, int start, int end) {
    final out = BytesBuilder(copy: false);
    final filter = RawZLibFilter.inflateFilter();
    filter.process(data, start, end);
    for (
      var part = filter.processed();
      part != null;
      part = filter.processed()
    ) {
      out.add(part);
      if (out.length > _Zip.most) break;
    }
    return out.takeBytes();
  }

  /// The dictionary that holds the text at [at], without those inside it.
  static String _dictionaryAround(String text, int at) {
    var depth = 0;
    var start = at;
    while (start > 0) {
      if (text.startsWith('>>', start)) depth++;
      if (text.startsWith('<<', start) && depth-- == 0) break;
      start--;
    }
    depth = 0;
    final out = StringBuffer();
    for (var i = start; i < text.length; i++) {
      if (text.startsWith('<<', i)) {
        depth++;
        i++;
      } else if (text.startsWith('>>', i)) {
        i++;
        if (--depth == 0) break;
      } else if (depth == 1) {
        out.write(text[i]);
      }
    }
    return out.toString();
  }

  /// A text string: `(literal)` or `<hex>`, in Latin-1 or UTF-16.
  static String _string(String text, String key) {
    final found = RegExp('$key\\s*([(<])').firstMatch(text);
    if (found == null) return '';
    final bytes = <int>[];
    var i = found.end;
    if (found.group(1) == '<') {
      final end = text.indexOf('>', i);
      final hex = text
          .substring(i, max(i, end))
          .replaceAll(RegExp(r'[^0-9A-Fa-f]'), '');
      for (var h = 0; h + 1 < hex.length; h += 2) {
        bytes.add(int.parse(hex.substring(h, h + 2), radix: 16));
      }
    } else {
      var depth = 1;
      for (; i < text.length; i++) {
        final c = text[i];
        if (c == r'\' && i + 1 < text.length) {
          i++;
          final octal = RegExp(r'[0-7]{1,3}').matchAsPrefix(text, i);
          if (octal != null) {
            bytes.add(int.parse(octal.group(0)!, radix: 8) & 0xff);
            i = octal.end - 1;
          } else {
            const escapes = {'n': 10, 'r': 13, 't': 9, 'b': 8, 'f': 12};
            if (text[i] != '\n' && text[i] != '\r') {
              bytes.add(escapes[text[i]] ?? text.codeUnitAt(i));
            }
          }
          continue;
        }
        if (c == '(') depth++;
        if (c == ')' && --depth == 0) break;
        bytes.add(text.codeUnitAt(i));
      }
    }
    final String value;
    if (bytes.length >= 2 && bytes[0] == 0xfe && bytes[1] == 0xff) {
      value = String.fromCharCodes([
        for (var b = 2; b + 1 < bytes.length; b += 2)
          bytes[b] << 8 | bytes[b + 1],
      ]);
    } else if (bytes.length >= 3 &&
        bytes[0] == 0xef &&
        bytes[1] == 0xbb &&
        bytes[2] == 0xbf) {
      value = utf8.decode(bytes.sublist(3), allowMalformed: true);
    } else {
      value = latin1.decode(bytes);
    }
    return value.replaceAll(RegExp(r'[\s\x00-\x1f]+'), ' ').trim();
  }
}
