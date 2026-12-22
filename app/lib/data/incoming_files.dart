// Books other apps hand to this one (backlog B11.2, B11.3): opened with it,
// shared to it, or dropped on it. The platform copies each into the cache,
// since access to the original ends with the hand-over.
import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';

class IncomingFile {
  const IncomingFile(this.path, this.name, {this.shared = false});
  final String path;
  final String name;

  /// Shared or dropped, which may mean "add it to the library", rather than
  /// opened from a list of files.
  final bool shared;

  static List<IncomingFile> parse(Object? value) => [
    for (final file in value is List ? value : const [])
      if (file is Map && file['path'] is String)
        IncomingFile(
          file['path'] as String,
          file['name'] as String? ?? '',
          shared: file['shared'] == true,
        ),
  ];

  /// Forgets the copy.
  Future<void> discard() async {
    try {
      await File(path).delete();
    } on FileSystemException {
      // The system clears the cache in time.
    }
  }
}

class IncomingFiles {
  const IncomingFiles([
    this._channel = const MethodChannel('dev.monterrey/files'),
  ]);
  final MethodChannel _channel;

  /// Calls [take] with the files that started the app, then with each lot that
  /// arrives. An empty lot is one that couldn't be read.
  Future<void> listen(void Function(List<IncomingFile>) take) async {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'opened') take(IncomingFile.parse(call.arguments));
    });
    try {
      final waiting = IncomingFile.parse(
        await _channel.invokeMethod<Object?>('ready'),
      );
      if (waiting.isNotEmpty) take(waiting);
    } on MissingPluginException {
      // Tests, and the desktop builds used while developing.
    }
  }

  void stop() => _channel.setMethodCallHandler(null);

  /// Lets [text] be dragged into another app (B11.2). Android starts the drag
  /// now; iOS starts its own when the finger is held, with this text. Null
  /// when the finger is lifted.
  Future<void> dragText(String? text) async {
    try {
      await _channel.invokeMethod<void>('drag', text);
    } on MissingPluginException {
      // As above.
    }
  }
}

/// The system's file picker.
Future<List<IncomingFile>> chooseBookFiles() async {
  final chosen = await openFiles(
    acceptedTypeGroups: const [
      XTypeGroup(
        label: 'Books',
        // Comics come under many names, or none: what's no book is refused
        // once it's read.
        mimeTypes: [
          'application/epub+zip',
          'application/pdf',
          'application/vnd.comicbook+zip',
          'application/vnd.comicbook-rar',
          'application/x-cbz',
          'application/x-cbr',
          'application/zip',
          'application/vnd.rar',
          'application/x-rar-compressed',
          'application/octet-stream',
        ],
        uniformTypeIdentifiers: ['public.data'],
      ),
    ],
  );
  return [for (final file in chosen) IncomingFile(file.path, file.name)];
}
