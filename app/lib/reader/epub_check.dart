import 'dart:isolate';

import 'package:archive/archive_io.dart';

/// What the reader says about a book locked with DRM (backlog-v1.md L7.2).
const protectedMessage =
    "This book is protected by DRM, and Cafe doesn't open protected books. "
    'Add a copy without DRM to the server.';

const _fontObfuscation = {
  'http://www.idpf.org/2008/embedding',
  'http://ns.adobe.com/pdf/enc#RC',
};

/// Whether the EPUB at [path] is encrypted with anything but font obfuscation
/// (which only scrambles embedded fonts), or carries an LCP licence. A file that
/// isn't a readable ZIP is left to the reader, which reports it as damaged.
/// The server refuses such books when it scans them; this catches one indexed
/// by an older server.
Future<bool> epubProtected(String path) =>
    Isolate.run(() => protectedSync(path));

bool protectedSync(String path) {
  InputFileStream? input;
  try {
    final stream = input = InputFileStream(path);
    final archive = ZipDecoder().decodeBuffer(stream);
    for (final file in archive.files) {
      switch (file.name.toLowerCase()) {
        case 'meta-inf/license.lcpl':
          return true;
        case 'meta-inf/encryption.xml':
          final xml = String.fromCharCodes(file.content as List<int>);
          final methods = RegExp(
            r'''EncryptionMethod\b[^>]*\bAlgorithm\s*=\s*["']([^"']*)["']''',
          ).allMatches(xml).map((m) => m.group(1)!);
          if (methods.any((a) => !_fontObfuscation.contains(a))) return true;
      }
    }
    return false;
  } catch (_) {
    return false;
  } finally {
    input?.closeSync();
  }
}
