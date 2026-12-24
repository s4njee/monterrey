import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monterrey/data/book_file.dart';
import 'package:monterrey/reader/narration.dart';
import 'package:monterrey/reader/print_page_list.dart';

final _shared = jsonDecode(
  File('../design/narration.json').readAsStringSync(),
) as Map<String, dynamic>;
List<Map<String, dynamic>> _cases(String name) =>
    (_shared[name] as List).cast<Map<String, dynamic>>();

void main() {
  for (final one in _cases('clocks')) {
    test('clock “${one['text']}”', () {
      final seconds = one['seconds'] as num?;
      expect(
        clockSeconds(one['text'] as String),
        seconds == null ? isNull : closeTo(seconds, 1e-6),
      );
    });
  }

  for (final one in _cases('files')) {
    test(one['name'] as String, () {
      expect([
        for (final clip in clipsOf(
          one['smil'] as String,
          one['path'] as String,
        ))
          {
            'href': clip.href,
            'id': clip.id,
            'audio': clip.audio,
            'begin': clip.begin,
            'end': clip.end,
          },
      ], one['clips']);
    });
  }

  group('a narrated EPUB', () {
    late Directory dir;
    late String epub;
    final sound = Uint8List.fromList([
      for (var i = 0; i < 2500000; i++) i * 31 >> 3 & 255,
    ]);

    setUp(() {
      dir = Directory.systemTemp.createTempSync('narration_test');
      epub = '${dir.path}/book.epub';
      String smil(String chapter, List<String> ids) =>
          '<smil xmlns="http://www.w3.org/ns/SMIL"><body>${[for (final (i, id) in ids.indexed) '<par><text src="$chapter#$id"/><audio src="sound/$chapter.mp3" clipBegin="${i}s" clipEnd="${i + 1}s"/></par>'].join()}</body></smil>';
      final archive = Archive();
      void add(String name, List<int> data, {bool stored = false}) => archive
          .addFile(ArchiveFile(name, data.length, data)..compress = !stored);
      add(
        'META-INF/container.xml',
        utf8.encode(
          '<container xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/book.opf"/></rootfiles></container>',
        ),
      );
      add(
        'OEBPS/book.opf',
        utf8.encode(
          '<package xmlns="http://www.idpf.org/2007/opf"><manifest>'
          '<item id="front" href="front.xhtml" media-type="application/xhtml+xml"/>'
          '<item id="a" href="part%20a.xhtml" media-type="application/xhtml+xml" media-overlay="as"/>'
          '<item id="b" href="b.xhtml" media-type="application/xhtml+xml" media-overlay="bs"/>'
          '<item id="as" href="a.smil" media-type="application/smil+xml"/><item id="bs" href="b.smil" media-type="application/smil+xml"/>'
          '</manifest><spine><itemref idref="front"/><itemref idref="a"/><itemref idref="b"/></spine></package>',
        ),
      );
      add(
        'OEBPS/a.smil',
        utf8.encode(smil('part%20a.xhtml', ['h', 's1', 's2', 's3'])),
      );
      add('OEBPS/b.smil', utf8.encode(smil('b.xhtml', ['t1', 't2'])));
      add('OEBPS/sound/stored.mp3', sound, stored: true);
      add('OEBPS/sound/packed.mp3', sound);
      File(epub).writeAsBytesSync(ZipEncoder().encode(archive)!);
    });
    tearDown(() => dir.deleteSync(recursive: true));

    test('says which chapters have a recording', () async {
      expect(await epubNarration(epub), {
        'OEBPS/part a.xhtml': 'OEBPS/a.smil',
        'OEBPS/b.xhtml': 'OEBPS/b.smil',
      });
      expect(await epubNarration('${dir.path}/none.epub'), isEmpty);
    });

    test('gives a player its sound, and clears it away', () async {
      final files = NarrationFiles(epub, directory: () async => dir);
      final stored = await files.path('OEBPS/sound/stored.mp3');
      expect(stored, endsWith('.mp3'));
      expect(await files.path('OEBPS/sound/stored.mp3'), stored);
      expect(File(stored).readAsBytesSync(), sound);
      final packed = await files.path('OEBPS/sound/packed.mp3');
      expect(File(packed).readAsBytesSync(), sound);
      await expectLater(files.path('OEBPS/none.mp3'), throwsA(anything));
      await files.clear();
      expect(dir.listSync().map((e) => e.path), [epub]);
    });

    test('reads on from the page being shown', () async {
      var here = (file: 'OEBPS/front.xhtml', progression: 0.0, ids: <String>{});
      final said = NarratedSentences(
        smil: await epubNarration(epub),
        files: ['OEBPS/front.xhtml', 'OEBPS/part a.xhtml', 'OEBPS/b.xhtml'],
        read: (path) => epubText(epub, path),
        sound: (path) async => '/$path',
        here: () => here,
        shown: (_) async {},
        chapters: {
          'OEBPS/part a.xhtml': {'s2'},
        },
      );
      // The first page has no recording: the chapter after it does.
      final first = (await said.first())!;
      expect(first.clip.id, 'h');
      expect(await said.recording(first), (
        path: '/OEBPS/sound/part a.xhtml.mp3',
        begin: 0.0,
        end: 1.0,
      ));
      expect(await said.before(first), isNull);

      here = (file: 'OEBPS/part a.xhtml', progression: 0.5, ids: {'s2', 's3'});
      final s2 = (await said.first())!;
      expect(s2.clip.id, 's2');
      final s1 = (await said.before(s2))!;
      final s3 = (await said.after(s2))!;
      expect([s1.clip.id, s3.clip.id], ['s1', 's3']);
      // Two chapters in one file.
      expect(await said.chapter(s1), isNot(await said.chapter(s2)));
      expect(await said.chapter(s3), await said.chapter(s2));
      final t1 = (await said.after(s3))!;
      expect(t1.clip.id, 't1');
      expect(await said.chapter(t1), isNot(await said.chapter(s3)));
      expect((await said.before(t1))!.clip.id, 's3');
      expect(await said.after((await said.after(t1))!), isNull);

      // A sentence that runs over the whole page.
      here = (file: 'OEBPS/part a.xhtml', progression: 0.3, ids: {});
      expect((await said.first())!.clip.id, 's1');
    });
  });

  test('a page says which ids start on it', () {
    expect(screenIds('cafe:{"span":0.5,"ids":["a","b"]}'), {'a', 'b'});
    expect(screenIds('cafe:{"span":0.5}'), isNull);
    expect(screenIds('213'), isNull);
    expect(screenSpan('cafe:{"span":0.5,"ids":["a","b"]}'), 0.5);
  });
}
