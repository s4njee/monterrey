// Sends a book to the server in parts (backlog B11.1, B11.2), as the web app
// does: each part starts where the last ended, so a dropped connection costs
// one at most.
import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:dio/dio.dart';

import 'api.dart';
import 'models.dart' show Json;

/// What the server made of an upload: the book's id, and whether it had the
/// very same file already.
typedef Uploaded = ({String id, bool existed});

enum UploadPhase { sending, waiting, adding }

/// Thrown when the person cancels.
class UploadCancelled implements Exception {
  const UploadCancelled();
}

class BookUpload {
  BookUpload(
    this.api,
    this.file,
    this.name, {
    this.onChange,
    this.pause = Future.delayed,
  });

  final MonterreyApi api;
  final File file;

  /// The file's name on the server, such as "Emma.epub".
  final String name;

  /// How much is sent, 0 to 1, and what's happening.
  final void Function(double, UploadPhase)? onChange;
  final Future<void> Function(Duration) pause;

  final _cancel = CancelToken();
  String? _id;

  /// Stops, and has the server drop what arrived.
  void cancel() {
    if (_cancel.isCancelled) return;
    _cancel.cancel();
    if (_id case final id?) {
      unawaited(
        api
            .answer('/api/admin/uploads/$id', method: 'DELETE')
            .then<void>((_) {})
            .catchError((Object _) {}),
      );
    }
  }

  Future<Uploaded> run() async {
    try {
      // A different book may have the name: try "Emma (2).epub".
      for (var copy = 1; ; copy++) {
        final sent = await _send(copy == 1 ? name : numbered(name, copy));
        if (sent != null) return sent;
        if (copy == 20) {
          throw const AppError(
            'The server already has other files with this name. Rename the '
            'file, then try again.',
          );
        }
      }
    } on DioException {
      throw const UploadCancelled(); // the only one answer() lets through
    }
  }

  static String numbered(String name, int copy) {
    final dot = name.lastIndexOf('.');
    return dot <= 0
        ? '$name ($copy)'
        : '${name.substring(0, dot)} ($copy)${name.substring(dot)}';
  }

  /// Null when the name is taken by another file.
  Future<Uploaded?> _send(String name) async {
    final size = await file.length();
    var at = 0;
    void tell(int sent, UploadPhase phase) =>
        onChange?.call(size == 0 ? 0 : min(1, sent / size), phase);
    tell(0, UploadPhase.sending);
    final started = await _persist(
      () => api.answer(
        '/api/admin/uploads/parts',
        data: {
          'filename': name,
          'size': size,
          'key': '$name|$size',
          'replaces': '',
        },
        cancel: _cancel,
      ),
      () => tell(at, UploadPhase.waiting),
    );
    if (started.status == 409) return null;
    if (started.status != 200) throw _refused(started);
    final id = _id = started.data['id'] as String;
    at = started.data['received'] as int? ?? 0;
    var part = started.data['partSize'] as int? ?? 8 << 20;
    var failures = 0;
    while (at < size) {
      final from = at;
      final end = min(size, from + part);
      ({int status, Json data})? answer;
      try {
        answer = await api.answer(
          '/api/admin/uploads/$id',
          method: 'PATCH',
          data: file.openRead(from, end),
          headers: {
            'Upload-Offset': '$from',
            Headers.contentLengthHeader: '${end - from}',
            Headers.contentTypeHeader: 'application/octet-stream',
          },
          sent: (count) => tell(from + count, UploadPhase.sending),
          cancel: _cancel,
        );
      } on AppError {
        // Asked below how much of it arrived.
      }
      final received = answer?.data['received'] as int?;
      if (answer != null && received != null && _settled(answer.status)) {
        if (received > at) failures = 0;
        at = received;
        tell(at, UploadPhase.sending);
        if (received > from) continue;
      } else if (answer?.status == 413 && part > _smallest) {
        part = max(_smallest, part ~/ 4); // a proxy's limit
        continue;
      } else if (answer != null && !_passing(answer.status)) {
        throw _refused(answer);
      }
      if (failures++ > _patience) throw _lost;
      tell(at, UploadPhase.waiting);
      await _wait(failures);
      final now = await _persist(
        () => api.answer(
          '/api/admin/uploads/$id',
          method: 'GET',
          cancel: _cancel,
        ),
        () => tell(at, UploadPhase.waiting),
      );
      if (now.status != 200) throw _refused(now);
      at = now.data['received'] as int? ?? at;
    }
    while (true) {
      tell(size, UploadPhase.adding);
      final done = await _persist(
        () => api.answer(
          '/api/admin/uploads/$id/finish',
          cancel: _cancel,
          wait: const Duration(seconds: 60),
        ),
        () => tell(size, UploadPhase.waiting),
      );
      switch (done) {
        case (status: 201, data: {'id': final String book}):
          return (id: book, existed: false);
        case (status: 409, data: {'book': final String book}):
          return (id: book, existed: true);
        case (status: 409, data: _):
          return null;
        case (status: 202, data: _):
          await _wait(1);
        default:
          throw _refused(done);
      }
    }
  }

  static const _smallest = 512 * 1024;

  /// How often in a row it's tried again: about five minutes in all.
  static const _patience = 12;
  static const _lost = AppError(
    'The connection to the server was lost. Try again: the upload goes on '
    'from where it stopped.',
    unreachable: true,
  );

  static bool _settled(int status) =>
      status == 409 || (status >= 200 && status < 300);
  static bool _passing(int status) =>
      status == 408 || status == 429 || (status >= 500 && status != 507);

  Future<void> _wait(int failures) async {
    await Future.any([
      pause(Duration(seconds: min(30, 1 << min(failures - 1, 5)))),
      _cancel.whenCancel,
    ]);
    if (_cancel.isCancelled) throw const UploadCancelled();
  }

  /// Asks again while the server can't be reached or is busy.
  Future<({int status, Json data})> _persist(
    Future<({int status, Json data})> Function() ask,
    void Function() waiting,
  ) async {
    for (var failures = 1; ; failures++) {
      try {
        final answer = await ask();
        if (!_passing(answer.status)) return answer;
      } on AppError {
        // Waited for below.
      }
      if (failures > _patience) throw _lost;
      waiting();
      await _wait(failures);
    }
  }

  static AppError _refused(({int status, Json data}) answer) {
    final said = answer.data['error'] as String?;
    return AppError(switch (answer.status) {
      401 => 'Your session expired. Sign in again.',
      403 => 'Only an administrator can add books to this server.',
      404 => 'The server no longer has this upload. Try again.',
      405 => 'This server is too old to take books from the app.',
      413 => 'This file is too large for the server.',
      507 => 'The server doesn’t have room for this book.',
      _ =>
        said == null || said.isEmpty
            ? 'The server could not add this book. Try again.'
            : '${said[0].toUpperCase()}${said.substring(1)}'
                  '${said.endsWith('.') ? '' : '.'}',
    }, status: answer.status);
  }
}
