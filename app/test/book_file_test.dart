// Opening a book file without a server (B11.3): what the app reads of one must
// be what the server would say, since places move to it on uploading. The
// expected numbers for the EPUBs are the server's own, from extractEPUB.
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monterrey/data/api.dart';
import 'package:monterrey/data/book_file.dart';
import 'package:monterrey/reader/comic_source.dart';

const _desktop = '../desktop/core/tests/fixtures';
const _comics = '../server/internal/comics/testdata';

void main() {
  late Directory temp;
  setUp(() => temp = Directory.systemTemp.createTempSync('book-file'));
  tearDown(() => temp.deleteSync(recursive: true));

  BookFile read(String path, [String? name]) =>
      readBookFileSync(path, name ?? path.split('/').last, temp.path);
  String write(String name, List<int> bytes) =>
      (File('${temp.path}/$name')..writeAsBytesSync(bytes)).path;
  String zip(String name, Map<String, List<int>> files) {
    final archive = Archive();
    files.forEach(
      (name, data) => archive.addFile(ArchiveFile(name, data.length, data)),
    );
    return write(name, ZipEncoder().encode(archive)!);
  }

  Matcher refuses(String words) => throwsA(
    isA<AppError>().having((e) => e.message, 'message', contains(words)),
  );

  test('an EPUB 3 reads as the server reads it', () {
    final book = read('$_desktop/epub3.epub');
    expect(book.format, 'epub');
    expect(book.json['title'], 'An EPUB 3 Fixture');
    expect(book.json['subtitle'], 'A Generated Fixture');
    expect(book.json['authors'], ['Ada Fixture']);
    expect(book.json['pageCount'], 3);
    expect(book.json['wordCount'], 1374);
    expect(
      [
        for (final c in book.json['contents'] as List)
          (c['title'], c['href'], c['startPosition'], c['pages']),
      ],
      [
        ('Chapter 1', 'OEBPS/ch1.xhtml', 1, 1),
        ('Chapter 2', 'OEBPS/ch2.xhtml', 2, 1),
        ('Chapter 3', 'OEBPS/ch3.xhtml', 3, 1),
      ],
    );
  });

  test('an EPUB 2 has its series, year and NCX contents', () {
    final json = read('$_desktop/epub2-ncx-only.epub').json;
    expect(json['title'], 'An EPUB 2 Fixture');
    expect(json['series'], 'Fixtures');
    expect(json['seriesIndex'], 2);
    expect(json['year'], 1899);
    expect((json['contents'] as List).length, 3);
  });

  test('covers, Japanese words and fixed layouts agree with the server', () {
    final fidelity = read('$_desktop/epub3-fidelity.epub');
    expect(fidelity.cover, isNull); // an SVG, which Flutter doesn't draw
    expect(fidelity.json['wordCount'], 84);
    expect(read('$_desktop/typography.epub').json['wordCount'], 837);
    final fixed = read('$_desktop/fixed-layout.epub');
    expect(fixed.cover, hasLength(44226));
    expect(fixed.json['layout'], 'fixed');
    expect(fixed.json['pageCount'], 3);
    final old = read('$_desktop/fixed-layout-epub2.epub').json;
    expect(old['layout'], 'fixed');
    expect(old['title'], 'Legacy Fixed Layout');
  });

  test("fixed-layout positions are Readium's own", () {
    for (final name in ['fixed-layout', 'fixed-layout-epub2']) {
      final expected =
          jsonDecode(
                File('$_desktop/$name.positions.json').readAsStringSync(),
              )['positions']
              as List;
      final positions = read('$_desktop/$name.epub').json['localPositions'];
      expect(positions, hasLength(expected.length));
      for (final (i, position) in (positions as List).indexed) {
        expect(position['href'], expected[i]['href']);
        expect(
          position['locations']['position'],
          expected[i]['locations']['position'],
        );
        expect(
          position['locations']['totalProgression'],
          closeTo(expected[i]['locations']['totalProgression'] as num, 1e-9),
        );
      }
    }
  });

  test('a chapter within a file starts part way through its pages', () {
    // Random text doesn't compress, so this file has several positions.
    final random = Random(1);
    final noise = base64.encode([
      for (var i = 0; i < 6000; i++) random.nextInt(256),
    ]);
    final path = zip('two.epub', {
      'META-INF/container.xml': utf8.encode(
        '<container><rootfiles><rootfile full-path="a b/p.opf"/>'
        '</rootfiles></container>',
      ),
      'a b/p.opf': utf8.encode(
        '<package version="3.0"><metadata>'
        '<dc:title xmlns:dc="d">T</dc:title></metadata><manifest>'
        '<item id="n" href="nav.xhtml" properties="nav"/>'
        '<item id="x" href="x%20y.xhtml" media-type="application/xhtml+xml"/>'
        '<item id="z" href="z.xhtml" media-type="application/xhtml+xml"/>'
        '</manifest><spine><itemref idref="z" linear="no"/>'
        '<itemref idref="x"/></spine></package>',
      ),
      'a b/nav.xhtml': utf8.encode(
        '<html><nav epub:type="toc" xmlns:epub="e"><ol>'
        '<li><a href="x%20y.xhtml">One</a></li>'
        '<li><a href="x%20y.xhtml#half">Two</a></li></ol></nav></html>',
      ),
      'a b/x y.xhtml': utf8.encode(
        '<html><body><p>$noise</p><p id="half">$noise</p></body></html>',
      ),
      'a b/z.xhtml': utf8.encode('<html/>'),
    });
    final json = read(path).json;
    final count = json['pageCount'] as int;
    expect(count, greaterThan(3));
    expect((json['localPositions'] as List).first['href'], 'a%20b/x%20y.xhtml');
    final contents = json['contents'] as List;
    expect(contents[1]['href'], 'a%20b/x%20y.xhtml#half');
    expect(contents[1]['startPosition'], closeTo(count / 2 + 1, 1));
    expect(contents[0]['pages'] + contents[1]['pages'], count);
  });

  test('RAR comics become CBZs with every page, in order', () {
    for (final path in [
      '$_desktop/ordinary.cbr',
      '$_desktop/solid.cbr',
      '$_comics/rar5.cbr',
      '$_comics/rar5-solid.cbr',
    ]) {
      final book = read(path);
      expect(book.format, 'cbz', reason: path);
      final pages = book.json['localComicPages'] as List;
      expect(pages, isNotEmpty);
      expect(book.json['pageCount'], pages.length);
      final archive = ZipDecoder().decodeBytes(
        File(book.repacked!).readAsBytesSync(),
      );
      for (final page in pages) {
        final data = archive.findFile(page['href'] as String)!.content as List;
        expect(data, isNotEmpty);
        expect(page['width'], greaterThan(0), reason: '$path ${page['href']}');
      }
      expect(book.cover, isNotEmpty);
      expect(Directory('${temp.path}/pages').existsSync(), false);
    }
  });

  test('locked and split comics are refused in plain words', () {
    expect(() => read('$_comics/password.cbr'), refuses('password'));
    expect(() => read('$_comics/password.cbz'), refuses('password'));
    expect(() => read('$_comics/split.part2.cbr'), throwsA(isA<AppError>()));
  });

  test('ComicInfo gives a comic its title, people, direction, chapters', () {
    final png = Uint8List(24)
      ..setAll(0, [0x89, 0x50, 0x4e, 0x47])
      ..[19] = 200
      ..[23] = 100;
    final json = read(
      zip('My_Comic.cbz', {
        'p10.png': png,
        'p2.png': png,
        'ComicInfo.xml': utf8.encode(
          '<ComicInfo><Series>S</Series><Number>3</Number><Writer>A, B</Writer>'
          '<Manga>YesAndRightToLeft</Manga><Pages>'
          '<Page Image="1" Bookmark="Middle"/></Pages></ComicInfo>',
        ),
      }),
    ).json;
    expect(json['title'], 'My Comic');
    expect(json['seriesIndex'], 3);
    expect(json['authors'], ['A', 'B']);
    expect(json['readingDirection'], 'rtl');
    expect((json['contents'] as List).single['startPosition'], 2);
    final pages = json['localComicPages'] as List;
    expect([for (final p in pages) p['href']], ['p2.png', 'p10.png']);
    expect(pages.first['spread'], true);
  });

  test('a PDF gives its pages, and a file that is no book is refused', () {
    expect(read('$_desktop/field-guide.pdf').json['pageCount'], greaterThan(0));
    expect(read('$_desktop/rotated-scan.pdf').format, 'pdf');
    expect(
      () => read(write('notes.txt', utf8.encode('hello'))),
      refuses('not TXT'),
    );
    expect(
      () => read(write('broken.epub', utf8.encode('hello'))),
      refuses('damaged'),
    );
    expect(() => read(write('x.epub', const [])), refuses('damaged'));
  });

  test('picture sizes come from every format comics use', () {
    final archive = ZipDecoder().decodeBytes(
      File('$_desktop/image-formats.cbz').readAsBytesSync(),
    );
    for (final file in archive.files.where((f) => isComicPage(f.name))) {
      final size = imageSize(Uint8List.fromList(file.content as List<int>));
      printOnFailure('${file.name} $size');
      if (!RegExp(r'\.(avif|heic|jxl|svg|tiff?)$').hasMatch(file.name)) {
        expect(size.$1, greaterThan(0), reason: file.name);
      }
    }
  });
}
