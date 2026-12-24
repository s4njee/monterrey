// The download queue (backlog A1.6, PAR-3). background_downloader does the
// transfers: they run in the background (Android WorkManager, iOS URLSession),
// two at a time in its holding queue, and a paused or interrupted one carries on
// with a Range request. This class keeps the queue's state for the pages,
// restores it when the app starts, and remembers paused books it can't resume.
import 'dart:async';
import 'dart:convert';

import 'package:background_downloader/background_downloader.dart';
import 'package:flutter/foundation.dart';

import 'api.dart';
import 'local_library.dart';
import 'models.dart';

enum DownloadState { queued, downloading, paused, failed }

/// A book in the queue.
class DownloadItem {
  const DownloadItem({
    required this.taskId,
    required this.bookId,
    required this.title,
    required this.state,
    this.progress = -1,
    this.size = -1,
    this.error,
    this.wifiOnly = false,
  });
  final String taskId;
  final String bookId;
  final String title;
  final DownloadState state;

  /// 0 to 1, or below 0 while unknown.
  final double progress;

  /// Bytes, or below 0 while unknown.
  final int size;
  final String? error;

  /// It waits for Wi-Fi.
  final bool wifiOnly;

  /// The same book in [state]; an error only stays with a failed book.
  DownloadItem copyWith({
    required DownloadState state,
    double? progress,
    int? size,
    String? error,
  }) => DownloadItem(
    taskId: taskId,
    bookId: bookId,
    title: title,
    state: state,
    progress: progress ?? this.progress,
    size: size ?? this.size,
    error: state == DownloadState.failed ? error ?? this.error : null,
    wifiOnly: wifiOnly,
  );
}

/// The queue's state for a transfer status, or null when it has left the queue.
DownloadState? downloadState(TaskStatus status) => switch (status) {
  TaskStatus.enqueued || TaskStatus.waitingToRetry => DownloadState.queued,
  TaskStatus.running => DownloadState.downloading,
  TaskStatus.paused => DownloadState.paused,
  TaskStatus.failed || TaskStatus.notFound => DownloadState.failed,
  TaskStatus.complete || TaskStatus.canceled => null,
};

/// What the queue needs from the downloader; tests give a fake.
abstract class DownloadTransport {
  Stream<TaskUpdate> get updates;

  /// Starts tracking tasks and collects updates from while the app was closed.
  Future<void> start();

  /// Tasks the downloader knows, with their last status (tracked in its database).
  Future<List<TaskRecord>> records();

  /// Tasks the downloader is running or holding.
  Future<List<Task>> active();
  Future<bool> enqueue(DownloadTask task);
  Future<bool> pause(DownloadTask task);

  /// Resumes from the part already downloaded; false when there's none.
  Future<bool> resume(DownloadTask task);
  Future<void> cancel(List<String> taskIds);

  /// Forgets a finished or cancelled task's record.
  Future<void> forget(String taskId);

  /// Enqueues again the tasks the system dropped while the app was killed.
  Future<void> reschedule();
}

class PluginTransport implements DownloadTransport {
  final _downloader = FileDownloader();

  @override
  Stream<TaskUpdate> get updates => _downloader.updates;

  @override
  Future<void> start() async {
    // A queue: two books at a time, the rest wait (and are listed as waiting).
    await _downloader.configure(
      globalConfig: [
        (Config.holdingQueue, (2, null, null)),
        // A book that wouldn't leave 200 MB free fails before it writes anything.
        (Config.checkAvailableSpace, 200),
      ],
    );
    await _downloader.trackTasks();
    await _downloader.resumeFromBackground();
  }

  @override
  Future<List<TaskRecord>> records() => _downloader.database.allRecords();
  @override
  Future<List<Task>> active() =>
      _downloader.allTasks(includeTasksWaitingToRetry: true);
  @override
  Future<bool> enqueue(DownloadTask task) => _downloader.enqueue(task);
  @override
  Future<bool> pause(DownloadTask task) => _downloader.pause(task);
  @override
  Future<bool> resume(DownloadTask task) => _downloader.resume(task);
  @override
  Future<void> cancel(List<String> taskIds) =>
      _downloader.cancelTasksWithIds(taskIds);
  @override
  Future<void> forget(String taskId) =>
      _downloader.database.deleteRecordWithId(taskId);
  @override
  Future<void> reschedule() => _downloader.rescheduleKilledTasks();
}

class Downloads extends ChangeNotifier {
  Downloads(this.local, {DownloadTransport? transport})
    : _transport = transport ?? PluginTransport();

  final LocalLibrary local;
  final DownloadTransport _transport;

  /// Counts finished and removed downloads, for whoever lists downloaded books.
  final completed = ValueNotifier(0);
  final _items = <String, DownloadItem>{};
  final _tasks = <String, DownloadTask>{};
  final _waiters = <String, Completer<void>>{};
  final _deletions = <String, Future<void>>{};
  final _starting = <String, Future<void>>{};
  late final Future<void> _ready = _initialize();
  Timer? _reschedule;

  StreamSubscription<TaskUpdate>? _updates;

  /// Paused books the downloader can't resume (they hadn't started), kept here.
  static const _heldKey = 'downloads.held';

  Future<void> _initialize() async {
    _updates = _transport.updates.listen(_onUpdate);
    await _transport.start();
    for (final record in await _transport.records()) {
      final task = record.task;
      if (task is! DownloadTask) continue;
      final state = downloadState(record.status);
      if (state == null) {
        await _transport.forget(task.taskId);
        continue;
      }
      _track(
        task,
        state,
        progress: record.progress,
        size: record.expectedFileSize,
        error: state == DownloadState.failed
            ? _message(record.exception).message
            : null,
      );
    }
    for (final task in await _held()) {
      if (!_items.containsKey(task.taskId)) {
        _track(task, DownloadState.paused);
      }
    }
    notifyListeners();
    // The plugin asks for this a few seconds after start-up.
    _reschedule = Timer(const Duration(seconds: 5), () {
      unawaited(_transport.reschedule().catchError((Object _) {}));
    });
  }

  /// Waits until the queue has been restored (for tests and the first page).
  Future<void> get ready => _ready;

  String _id(String account, Book book) => '$account-${storageKey(book.id)}';

  /// The queue for [account], in the order books were added.
  List<DownloadItem> items(String account) => [
    for (final item in _items.values)
      if (item.taskId.startsWith('$account-')) item,
  ];

  DownloadItem? item(String account, Book book) => _items[_id(account, book)];

  /// 0 to 1 while downloading, below 0 while waiting, null when not queued.
  double? progress(String account, Book book) => item(account, book)?.progress;

  bool has(String account, Book book) {
    final file = local.download(account, book);
    return file.existsSync() &&
        (book.size <= 0 || file.lengthSync() == book.size);
  }

  void _track(
    DownloadTask task,
    DownloadState state, {
    double progress = -1,
    int size = -1,
    String? error,
  }) {
    _tasks[task.taskId] = task;
    _items[task.taskId] = DownloadItem(
      taskId: task.taskId,
      bookId: task.metaData,
      title: task.displayName,
      state: state,
      progress: progress,
      size: size,
      error: error,
      wifiOnly: task.requiresWiFi,
    );
  }

  /// Adds [book] to the queue (or resumes it if it is paused or failed) and
  /// returns without waiting for it. With [wifiOnly] it waits for Wi-Fi
  /// (B10.2); asking for it again without lets it come any way there is.
  Future<void> queue(
    String account,
    Book book,
    MonterreyApi api, {
    required bool Function() sessionIsCurrent,
    bool wifiOnly = false,
  }) async {
    await _ready;
    final id = _id(account, book);
    await _deletions[id];
    if (!sessionIsCurrent()) {
      throw const AppError('Sign in again to download this book.');
    }
    if (has(account, book)) return;
    final existing = _items[id];
    if (existing != null) {
      if (wifiOnly) return;
      if (_tasks[id] case final task?
          when task.requiresWiFi &&
              existing.state != DownloadState.downloading) {
        await _release(id);
        await _transport.cancel([id]);
        await _transport.forget(id);
        _items.remove(id);
        _tasks.remove(id);
        await _start(account, book, api, id);
      } else if (existing.state == DownloadState.paused ||
          existing.state == DownloadState.failed) {
        await resume(id, api);
      }
      return;
    }
    await _start(account, book, api, id, wifiOnly: wifiOnly);
  }

  Future<void> _start(
    String account,
    Book book,
    MonterreyApi api,
    String id, {
    bool wifiOnly = false,
  }) async {
    if (_starting[id] case final starting?) return starting;
    final start = _schedule(account, book, api, id, wifiOnly);
    _starting[id] = start;
    try {
      await start;
    } finally {
      _starting.remove(id);
    }
  }

  /// Queues [book] and waits until it is downloaded (the reader opens it then).
  Future<void> get(
    String account,
    Book book,
    MonterreyApi api, {
    required bool Function() sessionIsCurrent,
  }) async {
    await queue(account, book, api, sessionIsCurrent: sessionIsCurrent);
    final id = _id(account, book);
    if (has(account, book) && !_items.containsKey(id)) return;
    return (_waiters[id] ??= Completer<void>()).future;
  }

  Future<void> _schedule(
    String account,
    Book book,
    MonterreyApi api,
    String id,
    bool wifiOnly,
  ) async {
    final file = local.download(account, book);
    final task = DownloadTask(
      taskId: id,
      // Comics come as CBZ, which the reader opens (a CBR is repacked).
      url: api
          .endpoint(
            '${api.bookPath(book.id)}/file${book.comic ? '?as=cbz' : ''}',
          )
          .toString(),
      headers: api.headers,
      baseDirectory: BaseDirectory.applicationSupport,
      directory: local.downloadDirectory(account),
      filename: local.filename(book),
      displayName: book.title,
      metaData: book.id,
      updates: Updates.statusAndProgress,
      allowPause: true,
      requiresWiFi: wifiOnly,
      retries: 2,
    );
    // A worker can outlive the Dart process. Attach to it when the app relaunches.
    final running = await _transport.active();
    if (running.any((task) => task.taskId == id) || has(account, book)) {
      if (has(account, book)) _finish(id);
      return;
    }
    if (await file.exists()) await file.delete();
    _track(task, DownloadState.queued);
    notifyListeners();
    if (!await _transport.resume(task) && !await _transport.enqueue(task)) {
      _items.remove(id);
      _tasks.remove(id);
      notifyListeners();
      throw const AppError('The download could not start. Try again.');
    }
  }

  /// Pauses a book in the queue. A book still waiting leaves the downloader and is
  /// kept here, paused, until it is resumed.
  Future<void> pause(String taskId) async {
    await _ready;
    final task = _tasks[taskId];
    final item = _items[taskId];
    if (task == null || item == null) return;
    if (item.state == DownloadState.paused) return;
    _items[taskId] = item.copyWith(state: DownloadState.paused);
    notifyListeners();
    if (item.state == DownloadState.downloading &&
        await _transport.pause(task)) {
      return; // The downloader reports paused, and keeps the part for resume.
    }
    await _hold(task);
    await _transport.cancel([taskId]);
    await _transport.forget(taskId);
  }

  /// Resumes a paused or failed book from where it stopped, or from the start.
  /// The request goes to [api]'s address with its sign-in: either may have
  /// changed since the book was queued (away from home, signed in again).
  Future<void> resume(String taskId, MonterreyApi api) async {
    await _ready;
    final old = _tasks[taskId];
    final item = _items[taskId];
    if (old == null || item == null) return;
    final url = Uri.parse(old.url);
    final task = _tasks[taskId] = old.copyWith(
      url: api
          .endpoint('${url.path}${url.hasQuery ? '?${url.query}' : ''}')
          .toString(),
      headers: api.headers,
    );
    _items[taskId] = item.copyWith(state: DownloadState.queued);
    notifyListeners();
    await _release(taskId);
    if (await _transport.resume(task)) return;
    final ok = await _transport.enqueue(task);
    if (!ok) {
      _items[taskId] = item.copyWith(
        state: DownloadState.failed,
        error: 'The download could not start. Try again.',
      );
      notifyListeners();
    }
  }

  /// Takes a book out of the queue and deletes what was downloaded of it.
  Future<void> cancel(String taskId) async {
    await _ready;
    // The book's file only appears once it is complete; the downloader deletes
    // its part file when the task is cancelled.
    _items.remove(taskId);
    _tasks.remove(taskId);
    notifyListeners();
    await _release(taskId);
    await _transport.cancel([taskId]);
    await _transport.forget(taskId);
    _complete(taskId, const AppError('The download was cancelled.'));
  }

  void _onUpdate(TaskUpdate update) {
    final id = update.task.taskId;
    final item = _items[id];
    if (update is TaskProgressUpdate) {
      if (item != null && update.progress >= 0 && update.progress <= 1) {
        _items[id] = item.copyWith(
          state: DownloadState.downloading,
          progress: update.progress,
          size: update.expectedFileSize > 0 ? update.expectedFileSize : null,
        );
        notifyListeners();
      }
      return;
    }
    if (update is! TaskStatusUpdate) return;
    final task = update.task;
    if (task is DownloadTask &&
        item == null &&
        update.status != TaskStatus.canceled) {
      // A task from before a restart that the queue hasn't seen yet.
      _tasks[id] = task;
    }
    switch (update.status) {
      case TaskStatus.complete:
        unawaited(_transport.forget(id).catchError((Object _) {}));
        completed.value++;
        _finish(id);
      case TaskStatus.canceled:
        // Cancelled here (or paused before it started): already handled.
        break;
      case TaskStatus.paused:
        if (_tasks[id] case final task?) {
          _track(
            task,
            DownloadState.paused,
            progress: item?.progress ?? -1,
            size: item?.size ?? -1,
          );
        }
        _complete(id, const AppError('The download was paused.'));
        notifyListeners();
      case TaskStatus.failed:
      case TaskStatus.notFound:
        final error = _message(update.exception, update.responseStatusCode);
        if (_tasks[id] case final task?) {
          _track(
            task,
            DownloadState.failed,
            progress: item?.progress ?? -1,
            size: item?.size ?? -1,
            error: error.message,
          );
        }
        _complete(id, error);
        notifyListeners();
      case TaskStatus.enqueued:
      case TaskStatus.waitingToRetry:
      case TaskStatus.running:
        if (_tasks[id] case final task?) {
          _track(
            task,
            downloadState(update.status)!,
            progress: item?.progress ?? -1,
            size: item?.size ?? -1,
          );
          notifyListeners();
        }
    }
  }

  AppError _message(TaskException? error, [int? code]) {
    final status =
        code ?? (error is TaskHttpException ? error.httpResponseCode : null);
    if (error is TaskFileSystemException) {
      // Before writing (the downloader checks free space) or while writing.
      final full = RegExp(
        'space|ENOSPC|No space|full',
        caseSensitive: false,
      ).hasMatch(error.description);
      return AppError(
        full
            ? 'This device doesn’t have room for this book. Free some space, '
                  'or remove downloaded books in Settings, then try again.'
            : 'The book couldn’t be saved on this device. Check its free '
                  'space, then try again.',
      );
    }
    return AppError(switch (status) {
      401 => 'Your session expired. Sign in again.',
      updateNeeded =>
        'This app is too old for this server. Please update the app.',
      _ => 'The download stopped. Check your connection or available storage and try again.',
    }, status: status);
  }

  void _finish(String id) {
    _items.remove(id);
    _tasks.remove(id);
    _complete(id);
    notifyListeners();
  }

  void _complete(String id, [Object? error]) {
    final waiter = _waiters.remove(id);
    if (waiter == null) return;
    if (error == null) {
      waiter.complete();
    } else {
      waiter.completeError(error);
    }
  }

  Future<List<DownloadTask>> _held() async {
    final raw = await local.setting('', _heldKey);
    if (raw == null) return [];
    try {
      return [
        for (final json in (jsonDecode(raw) as List).cast<Json>())
          if (Task.createFromJson(json) case final DownloadTask task) task,
      ];
    } catch (_) {
      return [];
    }
  }

  Future<void> _saveHeld(List<DownloadTask> tasks) => local.setSetting(
    '',
    _heldKey,
    jsonEncode([for (final task in tasks) task.toJson()]),
  );

  Future<void> _hold(DownloadTask task) async {
    final held = await _held();
    await _saveHeld([...held.where((t) => t.taskId != task.taskId), task]);
  }

  Future<void> _release(String taskId) async {
    final held = await _held();
    if (held.any((t) => t.taskId == taskId)) {
      await _saveHeld(held.where((t) => t.taskId != taskId).toList());
    }
  }

  /// Deletes a downloaded book (or takes it out of the queue).
  Future<void> remove(String account, Book book) {
    final id = _id(account, book);
    return _deletions.putIfAbsent(
      id,
      () => _remove(account, book, id).whenComplete(() {
        _deletions.remove(id);
      }),
    );
  }

  Future<void> _remove(String account, Book book, String id) async {
    await _ready;
    await _starting[id];
    if (_items.containsKey(id)) {
      await cancel(id);
    } else {
      await _transport.cancel([id]);
      _complete(id, const AppError('The download was removed.'));
    }
    final file = local.download(account, book);
    if (await file.exists()) await file.delete();
    await local.forgetDownload(account, book);
    completed.value++;
    notifyListeners();
  }

  @override
  void dispose() {
    _reschedule?.cancel();
    unawaited(_updates?.cancel());
    completed.dispose();
    super.dispose();
  }

  /// Stops [account]'s queue (signing out, or the session expired). Paused books
  /// stay listed so they can carry on after signing in again.
  Future<void> cancelAccount(String account) async {
    await _ready;
    await Future.wait([
      for (final entry in _starting.entries)
        if (entry.key.startsWith('$account-'))
          entry.value.catchError((Object _) {}),
    ]);
    final ids = [
      for (final task in await _transport.active())
        if (task.taskId.startsWith('$account-')) task.taskId,
    ];
    if (ids.isNotEmpty) await _transport.cancel(ids);
    for (final id in ids) {
      if (_tasks[id] case final task?) {
        await _hold(task);
        _items[id] = _items[id]!.copyWith(state: DownloadState.paused);
      }
      _complete(id, const AppError('Sign in again to download this book.'));
    }
    notifyListeners();
  }

  /// Forgets [account]'s queue altogether (signing out and deleting downloads).
  Future<void> clearAccount(String account) async {
    await cancelAccount(account);
    for (final id in [..._items.keys]) {
      if (id.startsWith('$account-')) await cancel(id);
    }
  }
}
