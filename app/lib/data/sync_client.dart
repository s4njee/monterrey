import 'dart:async';
import 'dart:math';

import 'api.dart';
import 'models.dart';
import 'sync_journal.dart';

class SyncClient {
  SyncClient({
    required this.account,
    required this.api,
    required this.journal,
    required this.onChanged,
    this.deviceId,
  });

  final String account;
  final MonterreyApi api;
  final SyncJournal journal;
  final Future<void> Function() onChanged;
  final int? deviceId;

  static const _progressInterval = Duration(seconds: 10);
  static const _pollInterval = Duration(seconds: 30);
  final _progressSentAt = <String, int>{};
  Timer? _timer;
  int? _wakeAt;
  Future<bool>? _running;
  bool _closed = false;
  bool _forceNext = false;
  bool _again = false;
  int _retryUntil = 0;
  int _consecutiveFailures = 0;

  static int now() => DateTime.now().millisecondsSinceEpoch;

  void schedule([Duration after = const Duration(seconds: 1)]) {
    if (_closed) return;
    final current = now();
    final wakeAt = max(current + after.inMilliseconds, _retryUntil);
    if (_wakeAt != null && _wakeAt! <= wakeAt) return;
    _timer?.cancel();
    _wakeAt = wakeAt;
    _timer = Timer(Duration(milliseconds: wakeAt - current), () {
      _wakeAt = null;
      if (_running != null) {
        _again = true;
      } else {
        unawaited(run());
      }
    });
  }

  void close() {
    _closed = true;
    _timer?.cancel();
  }

  Future<bool> run({bool flushProgress = false}) {
    if (_closed) return Future.value(false);
    final running = _running;
    if (running != null) {
      if (flushProgress) _forceNext = true;
      return running;
    }
    _timer?.cancel();
    _wakeAt = null;
    final work = _sync(flushProgress);
    _running = work.whenComplete(() {
      _running = null;
      if (_forceNext) {
        _forceNext = false;
        unawaited(run(flushProgress: true));
      } else if (_again) {
        schedule();
      }
      _again = false;
    });
    return _running!;
  }

  Future<bool> _sync(bool flushProgress) async {
    final sent = <SyncRecord>[];
    try {
      for (final change in await journal.pending(account)) {
        if (_closed) return false;
        if (change.retryAt > now()) {
          _wakeFor(change.retryAt);
          continue;
        }
        if (change.kind == SyncKind.progress && !flushProgress) {
          final eligible =
              (_progressSentAt[change.bookId] ?? 0) +
              _progressInterval.inMilliseconds;
          if (eligible > now()) {
            _wakeFor(eligible);
            continue;
          }
        }
        try {
          await _send(change);
          if (change.kind == SyncKind.progress) {
            _progressSentAt[change.bookId] = now();
          }
          sent.add(change);
        } on AppError catch (error) {
          if (!{400, 403, 404}.contains(error.status)) rethrow;
          final retry = now() + _retryDelay(change.attempts).inMilliseconds;
          await journal.defer(account, change, retry);
          _wakeFor(retry);
        }
      }
      var cursor = await journal.cursor(account);
      while (!_closed) {
        final page = await api.syncChanges(cursor);
        if (_closed) return false;
        final changes = (page['changes'] as List)
            .cast<Json>()
            .where((change) => knownSyncKind(change['kind']))
            .map(SyncRecord.fromServer)
            .toList();
        final next = page['nextCursor'] as int;
        await journal.applyPage(account, changes, next);
        if (page['hasMore'] != true || next <= cursor) break;
        cursor = next;
      }
      if (_closed) return false;
      await journal.acknowledge(account, sent, now());
      await onChanged();
      _consecutiveFailures = 0;
      _retryUntil = 0;
      schedule(_pollInterval);
      return true;
    } catch (_) {
      if (!_closed) {
        // A dropped response may follow a committed write. Keep its revision
        // until a full pull succeeds so repeating it is safe.
        _timer?.cancel();
        _wakeAt = null;
        final retry = _retryDelay(_consecutiveFailures++);
        _retryUntil = now() + retry.inMilliseconds;
        schedule(retry);
      }
      return false;
    }
  }

  void _wakeFor(int timestamp) =>
      schedule(Duration(milliseconds: max(1, timestamp - now())));

  Duration _retryDelay(int attempts) =>
      Duration(seconds: min(300, 2 << min(attempts, 8)));

  Future<void> _send(SyncRecord record) async {
    final body = {...record.value, 'updatedAt': record.updatedAt};
    switch (record.kind) {
      case SyncKind.progress:
        if (deviceId != null) body['deviceId'] = deviceId;
        await api.updateProgress(record.bookId, body);
      case SyncKind.opened:
      case SyncKind.status:
        await api.updateState(record.bookId, body);
      case SyncKind.highlight:
        await api.updateHighlight(record.bookId, record.id, body);
      case SyncKind.mark:
        await api.updateMark(record.bookId, record.id, body);
      case SyncKind.collection:
        await api.updateCollection(record.bookId, {
          'name': record.id,
          'updatedAt': record.updatedAt,
          'deleted': record.value['deleted'] ?? false,
        });
      case SyncKind.book:
        throw StateError('A server snapshot cannot be queued.');
    }
  }
}
