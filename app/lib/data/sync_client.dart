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
    this.quiet = false,
    this.saving = false,
  });

  final String account;
  final MonterreyApi api;
  final SyncJournal journal;

  /// Told when a sync ends, and whether it sent or brought anything.
  final Future<void> Function(bool changed) onChanged;
  final int? deviceId;

  static const _progressInterval = Duration(seconds: 10);
  static const _pollInterval = Duration(seconds: 30);

  /// While a book is open the server is asked less often, and less often still
  /// in Low Power Mode. The place is sent once pages stop turning, or after a
  /// minute of turning them (B16.9).
  static const _quietInterval = Duration(minutes: 5);
  static const _savingInterval = Duration(minutes: 15);
  static const _turningPause = Duration(seconds: 10);
  static const _longestWait = Duration(minutes: 1);

  /// Whether a book is open, and whether the device is saving power.
  bool quiet;
  bool saving;

  Duration get interval => !quiet
      ? _pollInterval
      : saving
      ? _savingInterval
      : _quietInterval;

  /// When a place turned to at [changed], last sent at [sent], may be sent.
  int progressDue(int changed, int sent) {
    final next = sent + _progressInterval.inMilliseconds;
    if (!quiet) return next;
    final paused = changed + _turningPause.inMilliseconds;
    final latest = sent + _longestWait.inMilliseconds;
    return max(next, min(paused, latest));
  }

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
    var resending = false;
    var changed = false;
    try {
      for (final change in await journal.pending(account)) {
        if (_closed) return false;
        if (change.retryAt > now()) {
          _wakeFor(change.retryAt);
          continue;
        }
        if (change.kind == SyncKind.progress && !flushProgress) {
          // Not sent yet: counted from the first look at it.
          final eligible = progressDue(
            change.updatedAt,
            _progressSentAt[change.bookId] ??= quiet ? now() : 0,
          );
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
          if (change.kind == SyncKind.session &&
              {400, 404}.contains(error.status)) {
            // Its book has gone, or the server is older: it can't be counted.
            sent.add(change);
            continue;
          }
          if (!{400, 403, 404}.contains(error.status)) rethrow;
          final retry = now() + _retryDelay(change.attempts).inMilliseconds;
          await journal.defer(account, change, retry);
          _wakeFor(retry);
        }
      }
      // Words (B4.7) and the diary (B10.8) weren't sent to an older version of
      // the app, whose cursor may be past some already: read everything once.
      final all = await journal.local.setting(account, 'syncsDiary') == '1';
      final kept = await journal.cursor(account);
      final known = await journal.local.setting(account, 'syncHistory');
      String? history;
      var cursor = all ? kept : 0;
      while (!_closed) {
        final page = await api.syncChanges(cursor);
        if (_closed) return false;
        final next = page['nextCursor'] as int;
        history = page['history'] as String?;
        if (kept > 0 &&
            (next < cursor || (history != null && history != known))) {
          // The cursor is from before the server was restored from a backup, or
          // from a version of the app that couldn't tell.
          resending = await _startAgain();
          break;
        }
        final changes = _changes(page);
        changed = changed || changes.isNotEmpty;
        await journal.applyPage(account, changes, next);
        if (page['hasMore'] != true || next <= cursor) break;
        cursor = next;
      }
      if (_closed) return false;
      if (!all) await journal.local.setSetting(account, 'syncsDiary', '1');
      if (history != null && history != known) {
        await journal.local.setSetting(account, 'syncHistory', history);
      }
      await journal.acknowledge(account, sent, now());
      await onChanged(changed || resending || sent.isNotEmpty);
      _consecutiveFailures = 0;
      _retryUntil = 0;
      schedule(resending ? const Duration(seconds: 1) : interval);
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

  List<SyncRecord> _changes(Json page) => (page['changes'] as List)
      .cast<Json>()
      .where((change) => knownSyncKind(change['kind']))
      .map(SyncRecord.fromServer)
      .toList();

  /// Reads all the server has, and queues what this device had from it since the
  /// backup. Nothing changes here until everything has been read. Returns
  /// whether there is something to send.
  Future<bool> _startAgain() async {
    final records = <SyncRecord>[];
    var cursor = 0;
    while (true) {
      final page = await api.syncChanges(cursor);
      if (_closed) return false;
      records.addAll(_changes(page));
      final next = page['nextCursor'] as int;
      final more = page['hasMore'] == true && next > cursor;
      cursor = next;
      if (!more) break;
    }
    final newer = await journal.newerThan(account, records);
    // A book the server doesn't have would be refused each time.
    final gone = <String>{};
    for (final id in {for (final record in newer) record.bookId}) {
      try {
        await api.detail(id);
      } on AppError catch (error) {
        if (!{403, 404}.contains(error.status)) rethrow;
        gone.add(id);
      }
      if (_closed) return false;
    }
    newer.removeWhere((record) => gone.contains(record.bookId));
    await journal.startAgain(account, records, newer, cursor);
    return newer.isNotEmpty;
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
      case SyncKind.word:
        await api.updateWord(record.bookId, record.id, body);
      case SyncKind.review:
        await api.updateReview(record.bookId, {
          'rating': record.value['rating'] ?? 0,
          'text': record.value['text'] ?? '',
          'updatedAt': record.updatedAt,
        });
      case SyncKind.reading:
        await api.updateReading(record.bookId, record.id, body);
      case SyncKind.session:
        await api.updateSession(record.bookId, record.id, record.value);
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
