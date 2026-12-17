import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monterrey/reader/epub_check.dart';

String _encryption(String algorithm) =>
    '<encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container" '
    'xmlns:enc="http://www.w3.org/2001/04/xmlenc#"><enc:EncryptedData>'
    '<enc:EncryptionMethod Algorithm="$algorithm"/>'
    '<enc:CipherData><enc:CipherReference URI="OEBPS/ch1.xhtml"/></enc:CipherData>'
    '</enc:EncryptedData></encryption>';

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('epub-check'));
  tearDown(() => dir.deleteSync(recursive: true));

  String write(String name, Map<String, String> files) {
    final archive = Archive();
    for (final MapEntry(:key, :value) in files.entries) {
      final bytes = utf8.encode(value);
      archive.addFile(ArchiveFile(key, bytes.length, bytes));
    }
    final file = File('${dir.path}/$name')
      ..writeAsBytesSync(ZipEncoder().encode(archive)!);
    return file.path;
  }

  test('only a real cipher or an LCP licence counts as DRM', () async {
    const mimetype = {'mimetype': 'application/epub+zip'};
    expect(await epubProtected(write('plain.epub', mimetype)), isFalse);
    expect(
      await epubProtected(
        write('fonts.epub', {
          ...mimetype,
          'META-INF/encryption.xml': _encryption(
            'http://www.idpf.org/2008/embedding',
          ),
        }),
      ),
      isFalse,
    );
    expect(
      await epubProtected(
        write('adept.epub', {
          ...mimetype,
          'META-INF/encryption.xml': _encryption(
            'http://www.w3.org/2001/04/xmlenc#aes128-cbc',
          ),
        }),
      ),
      isTrue,
    );
    expect(
      await epubProtected(
        write('lcp.epub', {...mimetype, 'META-INF/license.lcpl': '{}'}),
      ),
      isTrue,
    );
  });

  test('a file that is not a ZIP is left to the reader', () async {
    final empty = File('${dir.path}/empty.epub')..writeAsBytesSync([]);
    final png = File('${dir.path}/image.epub')
      ..writeAsBytesSync([0x89, 0x50, 0x4e, 0x47]);
    expect(await epubProtected(empty.path), isFalse);
    expect(await epubProtected(png.path), isFalse);
    expect(await epubProtected('${dir.path}/missing.epub'), isFalse);
  });
}
