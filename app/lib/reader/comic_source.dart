import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';

import '../data/api.dart';
import '../data/models.dart';

typedef ComicBytes = Future<Uint8List> Function(ComicPage page);

class ComicArchive {
  ComicArchive._(this._isolate, this._requests, this.entries);

  final Isolate _isolate;
  final SendPort _requests;
  final List<String> entries;

  static Future<ComicArchive> open(File file) async {
    final opened = ReceivePort();
    final worker = await Isolate.spawn(_serve, (file.path, opened.sendPort));
    try {
      final result = await opened.first.timeout(const Duration(seconds: 15));
      if (result is! (SendPort, List<String>)) {
        throw const AppError('The comic archive could not be opened.');
      }
      return ComicArchive._(worker, result.$1, result.$2);
    } catch (_) {
      worker.kill();
      rethrow;
    } finally {
      opened.close();
    }
  }

  static void _serve((String, SendPort) args) {
    InputFileStream? input;
    try {
      final stream = input = InputFileStream(args.$1);
      final directory = ZipDirectory.read(stream);
      final images = <String, ZipFileHeader>{};
      for (final entry in directory.fileHeaders) {
        final name = entry.filename.replaceAll('\\', '/');
        final type = ((entry.externalFileAttributes ?? 0) >> 16) & 0xf000;
        if (isComicPage(name) &&
            (entry.versionMadeBy >> 8 != 3 || type == 0 || type == 0x8000)) {
          images[name] = entry;
        }
      }
      final ordered = images.keys.indexed.toList()
        ..sort((a, b) {
          final order = compareComicEntries(a.$2, b.$2);
          return order == 0 ? a.$1.compareTo(b.$1) : order;
        });
      final requests = ReceivePort();
      args.$2.send((
        requests.sendPort,
        [for (final entry in ordered) entry.$2],
      ));
      requests.listen((message) {
        if (message == null) {
          requests.close();
          stream.closeSync();
          return;
        }
        final (name, response) = message as (String, SendPort);
        try {
          final entry = images[name];
          if (entry == null ||
              (entry.uncompressedSize ?? 0) > 80 * 1024 * 1024) {
            response.send(null);
            return;
          }
          stream.position = entry.localHeaderOffset!;
          final data = ZipFile(stream, entry).content;
          final bytes = data is Uint8List ? data : Uint8List.fromList(data);
          response.send(TransferableTypedData.fromList([bytes]));
        } catch (_) {
          response.send(null);
        }
      });
    } catch (_) {
      input?.closeSync();
      args.$2.send(null);
    }
  }

  Future<Uint8List> read(String name) async {
    final reply = ReceivePort();
    try {
      _requests.send((name.replaceAll('\\', '/'), reply.sendPort));
      final value = await reply.first.timeout(const Duration(seconds: 15));
      if (value is TransferableTypedData) {
        return value.materialize().asUint8List();
      }
      throw const AppError('This comic page is missing or damaged.');
    } finally {
      reply.close();
    }
  }

  void close() {
    _requests.send(null);
    // The worker releases its stream when the last request is processed.
    Future<void>.delayed(const Duration(seconds: 2), _isolate.kill);
  }
}

final _extension = RegExp(
  r'\.(jpe?g|png|gif|webp|avif|bmp)$',
  caseSensitive: false,
);

/// Whether an entry of an archive is a page, not a stray thumbnail.
bool isComicPage(String name) =>
    _extension.hasMatch(name) &&
    !name.split('/').any((part) => part == '__MACOSX' || part.startsWith('.'));

final _chunks = RegExp(r'[0-9]+|[^0-9]+');
final _zeros = RegExp(r'^0+');

int compareComicEntries(String a, String b) {
  final left = _chunks.allMatches(a.toLowerCase()).iterator;
  final right = _chunks.allMatches(b.toLowerCase()).iterator;
  while (left.moveNext()) {
    if (!right.moveNext()) return 1;
    final x = left.current[0]!;
    final y = right.current[0]!;
    if (x == y) continue;
    if (_digit(x) && _digit(y)) {
      final first = x.replaceFirst(_zeros, '');
      final second = y.replaceFirst(_zeros, '');
      final length = first.length.compareTo(second.length);
      if (length != 0) return length;
      final value = first.compareTo(second);
      return value != 0 ? value : x.length.compareTo(y.length);
    }
    return x.compareTo(y);
  }
  return right.moveNext() ? -1 : 0;
}

bool _digit(String value) =>
    value.codeUnitAt(0) >= 48 && value.codeUnitAt(0) <= 57;
