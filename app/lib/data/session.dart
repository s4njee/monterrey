import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/accent.dart';
import 'addresses.dart';
import 'api.dart';
import 'device_name.dart';
import 'download_policy.dart';
import 'downloads.dart';
import 'local_library.dart';
import 'models.dart';
import 'reading_defaults.g.dart';
import 'reading_marks.dart';
import 'reading_settings.dart';
import 'reading_sync.dart';
import 'sync_client.dart';
import 'sync_journal.dart';

class Session extends ChangeNotifier {
  Session(
    this.local, {
    FlutterSecureStorage storage = const FlutterSecureStorage(),
    DownloadTransport? downloadTransport,
  }) : _secure = storage,
       downloads = Downloads(local, transport: downloadTransport),
       journal = SyncJournal(local) {
    downloads.completed.addListener(_downloadsChanged);
  }

  final LocalLibrary local;
  final Downloads downloads;
  final SyncJournal journal;
  SyncClient? _sync;
  SyncSnapshot _snapshot = SyncSnapshot([], []);
  int _snapshotRequest = 0;
  int _issuedAt = 0;
  int? _deviceId;

  /// This device's name on the server (PR-3): its model unless renamed.
  String? deviceName;
  int? lastSyncedAt;
  int get pendingChanges => _snapshot.pending.length;
  final syncUpdates = ValueNotifier(0);
  final readingMarksUpdates = ValueNotifier(0);
  final FlutterSecureStorage _secure;
  static const _sessionKey = 'monterrey.session';
  Future<void> _writes = Future.value();

  /// The home address: it names the account, so local data stays put when the
  /// app reaches the server another way.
  Uri? server;

  /// The away address (A1.3): Tailscale or a tunnel, used when home doesn't answer.
  Uri? away;

  /// The address requests go to: home or away, whichever answered first.
  Uri? active;
  bool get usingAway => away != null && active == away;
  DateTime? _probedAt;
  Future<void>? _choosing;
  String? _network;
  Timer? _watch;

  /// Asks an address for /healthz; tests replace it.
  Future<bool> Function(Uri) healthy = answersHealthz;
  String? username;

  /// Why this device was signed out, shown on the sign-in screen; null when
  /// the person signed out themselves.
  String? signedOutReason;
  String? _token;
  int? _userId;
  MonterreyApi? api;
  bool ready = false;
  AppError? startupError;
  ThemeMode theme = ThemeMode.system;

  /// The app's accent colour (Settings), kept on this device.
  AppAccent accent = AppAccent.fallback;

  /// Reading settings shared with the user's other devices (`/api/me/settings`).
  ReadingSettings reading = const ReadingSettings();
  int _readingAt = 0; // client time (ms) of `reading`
  bool _readingDirty = false; // changed here, not yet on the server
  Future<void>? _readingSync;

  /// Learned reading speed; 250 until the server has measured enough pages.
  double wordsPerMinute = 250;
  final List<Json> _speedSamples = [];
  Set<String> _downloaded = {};
  Map<String, Json> _states = {};

  String get account => storageKey('$server|$_userId');
  bool get authenticated => api != null;
  bool downloaded(Book book) => _downloaded.contains(book.id);
  Book withLocalState(Book book) => book.withState(
    _snapshot.mergedBook(book.id, {...book.state, ...?_states[book.id]}),
  );

  int _timestamp([int after = 0]) =>
      _issuedAt = max(SyncClient.now(), max(_issuedAt + 1, after + 1));

  Future<bool> syncNow({bool flushProgress = false}) async {
    unawaited(syncReading());
    return _sync?.run(flushProgress: flushProgress) ?? false;
  }

  @override
  void dispose() {
    _watch?.cancel();
    _sync?.close();
    api?.close();
    syncUpdates.dispose();
    readingMarksUpdates.dispose();
    downloads.dispose();
    super.dispose();
  }

  Future<void> initialize() async {
    startupError = null;
    try {
      final raw = await _secure.read(key: _sessionKey);
      if (raw != null) {
        final saved = jsonDecode(raw) as Json;
        server = serverAddress(saved['server'] as String);
        final savedAway = saved['away'] as String?;
        away = savedAway == null ? null : Uri.parse(savedAway);
        active = server;
        username = saved['username'] as String?;
        _userId = saved['id'] as int?;
        _token = saved['token'] as String?;
        _deviceId = saved['deviceId'] as int?;
        deviceName = saved['deviceName'] as String?;
        if (_token != null && _userId != null) {
          await _loadAccount();
          _setApi();
        }
      }
      ready = true;
      _watchNetwork();
      unawaited(chooseAddress(force: true));
      // Restore the download queue (paused and waiting books) for Settings.
      unawaited(downloads.ready.catchError((Object _) {}));
    } catch (_) {
      startupError = const AppError(
        'Your local library could not open. Try again.',
      );
    }
    notifyListeners();
  }

  Future<void> _persist() {
    final data = server == null
        ? null
        : jsonEncode({
            'server': server.toString(),
            if (away != null) 'away': away.toString(),
            if (_userId != null) 'id': _userId,
            if (username != null) 'username': username,
            if (_token != null) 'token': _token,
            if (_deviceId != null) 'deviceId': _deviceId,
            if (deviceName != null) 'deviceName': deviceName,
          });
    final write = _writes.then(
      (_) => data == null
          ? _secure.delete(key: _sessionKey)
          : _secure.write(key: _sessionKey, value: data),
    );
    _writes = write.catchError((Object _) {});
    return write;
  }

  /// Checks [input] is a Monterrey server and keeps it as home. With [awayInput],
  /// the away address is tried when home can't be reached.
  Future<void> connect(String input, {String? awayInput}) async {
    final address = serverAddress(input);
    final second = _awayAddress(awayInput, address);
    var reached = address;
    try {
      await _check(address);
    } on AppError catch (error) {
      if (!error.unreachable || second == null) rethrow;
      await _check(second);
      reached = second;
    }
    server = address;
    away = second;
    active = reached;
    _probedAt = DateTime.now();
    await _persist();
    _watchNetwork();
    notifyListeners();
  }

  Future<void> _check(Uri address) async {
    final probe = MonterreyApi(address);
    try {
      await probe.check();
    } finally {
      probe.close();
    }
  }

  Uri? _awayAddress(String? input, Uri home) {
    if (input == null || input.trim().isEmpty) return null;
    final address = serverAddress(input);
    if (address == home) {
      throw const AppError('The away address is the same as the home address.');
    }
    return address;
  }

  /// Sets or clears (empty [input]) the away address, then picks the address to use.
  Future<void> setAway(String input) async {
    final home = server;
    if (home == null) return;
    away = _awayAddress(input, home);
    if (away == null) _useAddress(home);
    await _persist();
    _watchNetwork();
    notifyListeners();
    await chooseAddress(force: true);
  }

  /// Asks home and away for /healthz and uses whichever answers first. Without
  /// [force], only when [addressCheckEvery] has passed since the last check.
  Future<void> chooseAddress({bool force = false}) {
    final home = server;
    final second = away;
    if (home == null) return Future.value();
    if (second == null) {
      _useAddress(home);
      return Future.value();
    }
    final last = _probedAt;
    if (!force &&
        last != null &&
        DateTime.now().difference(last) < addressCheckEvery) {
      return Future.value();
    }
    return _choosing ??= () async {
      _probedAt = DateTime.now();
      final found = await firstAnswering([home, second], healthy);
      if (found != null && server == home && away == second) {
        _useAddress(found);
      }
    }().whenComplete(() => _choosing = null);
  }

  void _useAddress(Uri address) {
    if (active == address) return;
    active = address;
    if (_token != null && api != null) {
      final old = api;
      _setApi();
      old?.close();
    }
    notifyListeners();
  }

  /// A request couldn't reach the server: try the other address soon, at most
  /// every 15 seconds while offline.
  void _unreachable() {
    final last = _probedAt;
    if (away == null ||
        (last != null &&
            DateTime.now().difference(last) < const Duration(seconds: 15))) {
      return;
    }
    unawaited(chooseAddress(force: true));
  }

  /// Checks again when this device joins another network (and every
  /// [addressCheckEvery]); call it when the app comes back to the front, too.
  Future<void> checkNetwork() async {
    if (away == null) return;
    final now = await networkSignature();
    final changed = _network != null && now != _network;
    _network = now;
    await chooseAddress(force: changed);
  }

  void _watchNetwork() {
    _watch?.cancel();
    _watch = null;
    if (away == null) return;
    _watch = Timer.periodic(
      const Duration(seconds: 30),
      (_) => unawaited(checkNetwork()),
    );
    unawaited(checkNetwork());
  }

  Future<void> changeServer() async {
    _watch?.cancel();
    away = null;
    active = null;
    server = null;
    _userId = null;
    username = null;
    await _persist();
    notifyListeners();
  }

  Future<void> signIn(String name, String password) async {
    final login = MonterreyApi(active ?? server!);
    try {
      final model = await deviceModel();
      final Json result;
      try {
        result = await login.login(name.trim(), password, deviceName: model);
      } on AppError catch (error) {
        if (error.status == 401 && await login.needsSetup()) {
          throw AppError(
            'This server has no accounts yet. Open ${login.server} in a browser '
            'to create the administrator account, then sign in here.',
            status: 409,
          );
        }
        rethrow;
      }
      signedOutReason = null;
      final user = result['user'] as Json;
      _userId = user['id'] as int;
      username = user['username'] as String;
      _token = result['token'] as String;
      _deviceId = (result['device'] as Json?)?['id'] as int?;
      deviceName = (result['device'] as Json?)?['name'] as String? ?? model;
      await _loadAccount();
      await _persist();
      _setApi();
      notifyListeners();
    } finally {
      login.close();
    }
  }

  void _setApi() {
    final token = _token;
    final client = api = MonterreyApi(
      active ?? server!,
      token: token,
      onUnauthorized: () {
        if (_token == token) {
          signedOutReason =
              'The server ended this device’s sign-in. Sign in again: your '
              'downloads and the reading not yet sent are kept.';
          unawaited(_expire().catchError((Object _) {}));
        }
      },
      onUnreachable: _unreachable,
    );
    final key = account;
    _sync?.close();
    _sync = SyncClient(
      account: key,
      api: client,
      journal: journal,
      deviceId: _deviceId,
      onChanged: () => _refreshSync(key),
    )..schedule(Duration.zero);
    unawaited(syncReading());
    unawaited(_nameDevice(client));
  }

  /// Devices signed in before PR-3 are all "Monterrey on Android" or "on iOS":
  /// they take the model's name once. Tried again at the next start on failure.
  Future<void> _nameDevice(MonterreyApi client) async {
    final id = _deviceId;
    final known = deviceName;
    if (id == null || (known != null && !isOldDeviceName(known))) return;
    try {
      var name = known;
      if (name == null) {
        final devices = await client.devices();
        name =
            devices.where((d) => d['id'] == id).firstOrNull?['name'] as String?;
      }
      if (name != null && isOldDeviceName(name)) {
        name = await deviceModel();
        await client.renameDevice(id, name);
      }
      if (name == null || api != client) return;
      deviceName = name;
      await _persist();
      notifyListeners();
    } catch (_) {}
  }

  /// Renames this device on the server, for the device list and "Continue
  /// from" prompts on the user's other devices (PR-3).
  Future<void> renameDevice(String input) async {
    final id = _deviceId;
    final client = api;
    final name = fitDeviceName(input);
    if (name.isEmpty) throw const AppError('Enter a name for this device.');
    if (id == null || client == null) {
      throw const AppError('Sign in again to rename this device.');
    }
    await client.renameDevice(id, name);
    deviceName = name;
    await _persist();
    notifyListeners();
  }

  /// Changes the password, then signs this device straight back in: the server
  /// signs out every session and device, so only the others need to sign in again.
  Future<void> changePassword(String current, String next) async {
    final client = api;
    final name = username;
    if (client == null || name == null) {
      throw const AppError('Your session expired. Sign in again.');
    }
    await client.changePassword(current, next);
    // Our token is revoked too. Stop syncing with it, and clear it so its late 401s
    // (see _setApi) don't sign out the session we are about to create.
    _sync?.close();
    _sync = null;
    _token = null;
    try {
      await signIn(name, next);
    } catch (_) {
      await _expire();
      throw const AppError(
        'Your password was changed. Sign in again with the new password.',
      );
    } finally {
      if (!identical(api, client)) client.close();
    }
  }

  Future<void> _expire() async {
    final key = account;
    _sync?.close();
    _sync = null;
    api?.close();
    api = null;
    _token = null;
    _deviceId = null;
    deviceName = null;
    notifyListeners();
    await _persist();
    await downloads.cancelAccount(key);
  }

  Future<void> signOut({required bool removeDownloads}) async {
    final client = api;
    final key = account;
    if (client == null) return;
    try {
      await client.logout();
    } on AppError catch (error) {
      if (!error.unreachable && error.status != 401) rethrow;
    }
    await downloads.cancelAccount(key);
    if (removeDownloads) {
      await downloads.clearAccount(key);
      for (final book in await local.downloadRecords(key)) {
        await downloads.remove(key, book);
      }
    }
    if (api == client) await _expire();
  }

  Future<void> _loadAccount() async {
    final key = account;
    _states = await local.states(key);
    await _refreshSync(key);
    final localClock = _states.values.fold(
      0,
      (at, state) => max(at, state['progressUpdatedAt'] as int? ?? 0),
    );
    _issuedAt = _snapshot.pending.fold(
      localClock,
      (at, record) => max(at, record.updatedAt),
    );

    _downloaded = await _downloadIds(key);
    final savedTheme = await local.setting(key, 'theme');
    theme = ThemeMode.values.firstWhere(
      (mode) => mode.name == savedTheme,
      orElse: () => ThemeMode.system,
    );
    accent = AppAccent.byName(await local.setting(key, 'accent'));
    final savedReading = await local.setting(key, 'reading');
    if (savedReading != null) {
      // Stored without "v" before format v2 (M5): converted by fromJson.
      reading = ReadingSettings.fromJson(jsonDecode(savedReading) as Json);
      _readingAt =
          int.tryParse(await local.setting(key, 'readingAt') ?? '') ?? 0;
      _readingDirty = await local.setting(key, 'readingDirty') == 'true';
    } else {
      // M2 stored a 5-step text size, which was steps 1–5 of the M5 scale.
      final old = int.tryParse(await local.setting(key, 'textSize') ?? '');
      reading = old == null
          ? const ReadingSettings()
          : ReadingSettings.fromV1({'textSize': (old + 1).clamp(0, 6)});
      _readingAt = 0;
      _readingDirty = false;
    }
    wordsPerMinute =
        double.tryParse(await local.setting(key, 'wpm') ?? '') ?? 250;
    storageLimit =
        int.tryParse(await local.setting(key, 'storageLimit') ?? '') ?? 0;
    pageTurn =
        PageTurn.values.asNameMap()[await local.setting(key, 'pageTurn')] ??
        PageTurn.slide;
    readerBrightness = {
      for (final theme in PageTheme.values)
        if (double.tryParse(
              await local.setting(key, 'brightness.${theme.name}') ?? '',
            )
            case final double level)
          theme: level.clamp(0, 1),
    };
    readerClock = await local.setting(key, 'readerClock') == 'true';
  }

  Future<Set<String>> _downloadIds(String key) async => {
    for (final book in await local.downloadRecords(key))
      if (downloads.has(key, book)) book.id,
  };

  void _downloadsChanged() {
    // A worker can finish while nobody is waiting for its result.
    final key = account;
    unawaited(
      _downloadIds(key)
          .then((ids) {
            if (account == key && !setEquals(ids, _downloaded)) {
              final more = ids.difference(_downloaded).isNotEmpty;
              _downloaded = ids;
              notifyListeners();
              // A new download may take the total over the storage limit.
              if (more) unawaited(keepUnderLimit().catchError((Object _) => 0));
            }
          })
          .catchError((Object _) {}),
    );
  }

  Future<void> setTheme(ThemeMode value) async {
    theme = value;
    notifyListeners();
    await local.setSetting(account, 'theme', value.name);
  }

  Future<void> setAccent(AppAccent value) async {
    accent = value;
    notifyListeners();
    await local.setSetting(account, 'accent', value.name);
  }

  /// Changes the reading settings here and queues them for the user's other devices.
  Future<void> setReading(ReadingSettings value) async {
    if (value == reading) return;
    reading = value;
    _readingAt = _timestamp(_readingAt);
    _readingDirty = true;
    notifyListeners();
    await _storeReading(account);
    unawaited(syncReading());
  }

  Future<void> _storeReading(String key) async {
    await local.setSetting(
      key,
      'reading',
      jsonEncode({'v': ReadingDefaults.version, ...reading.toJson()}),
    );
    await local.setSetting(key, 'readingAt', '$_readingAt');
    await local.setSetting(key, 'readingDirty', '$_readingDirty');
  }

  /// Exchanges reading settings and speed samples with the server. Last write
  /// wins by client time, so a change made offline is kept unless another
  /// device made a newer one.
  Future<void> syncReading() =>
      _readingSync ??= _syncReading().whenComplete(() => _readingSync = null);

  Future<void> _syncReading() async {
    final client = api;
    final key = account;
    if (client == null) return;
    try {
      final sentAt = _readingAt;
      final sent = _readingDirty;
      final Json result = sent
          ? await client.saveReadingSettings(reading.toJson(), sentAt)
          : await client.readingSettings();
      // A change made here during the request is sent by the next sync.
      if (api != client || _readingAt != sentAt) return;
      final at = result['updatedAt'] as int? ?? 0;
      // After a PUT the server returns the winner (ours, or a newer device's).
      if (sent || at > _readingAt) {
        final remote = ReadingSettings.fromJson(
          result['settings'] as Json,
          version: result['version'] as int?,
        );
        final changed = remote != reading;
        reading = remote;
        _readingAt = max(at, sentAt);
        _readingDirty = false;
        await _storeReading(key);
        if (changed) notifyListeners();
      }
      if (_speedSamples.isNotEmpty) {
        final batch = List<Json>.of(_speedSamples);
        _speedSamples.clear();
        final speed = await client.readingSpeed(batch);
        wordsPerMinute =
            (speed['wordsPerMinute'] as num?)?.toDouble() ?? wordsPerMinute;
        await local.setSetting(key, 'wpm', '$wordsPerMinute');
      }
    } on AppError {
      // Offline or signed out: the settings stay marked for the next sync.
    }
  }

  /// Records time spent on pages just read (words ÷ seconds) for the learned
  /// reading speed. Samples are sent with the next sync; the server drops pauses.
  void recordReading({required double words, required double seconds}) {
    if (words <= 0 || seconds < 3 || seconds > 300) return;
    _speedSamples.add({'words': words, 'seconds': seconds});
    if (_speedSamples.length >= 20) unawaited(syncReading());
  }

  Future<List<Book>> offlineBooks() async => [
    for (final book in await local.downloadRecords(account))
      if (downloads.has(account, book)) withLocalState(book),
  ];

  Future<Book> detail(Book summary) async {
    final key = account;
    final client = api;
    final cached = await local.cachedBook(key, summary.id);
    try {
      if (client == null) throw const AppError('Sign in again.', status: 401);
      final fresh = await client.detail(summary.id);
      final same = cached != null && cached.size == fresh.size;
      final record = Book({
        ...fresh.json,
        if (same) ...{
          'localPositions': cached.positions,
          'localComicPages': cached.comicPages
              .map((page) => page.json)
              .toList(),
        },
      });
      // A downloaded copy keeps the server's latest details (contents, section
      // positions, metadata) while the file itself is unchanged.
      if (same && downloads.has(key, cached) && account == key) {
        await local.cacheBook(key, record);
      }
      return withLocalState(record);
    } on AppError catch (error) {
      if (cached == null ||
          !downloads.has(key, cached) ||
          (!error.unreachable && error.status != 404)) {
        rethrow;
      }
      return withLocalState(cached);
    }
  }

  // Cache both thumbnail sizes. Callers share in-flight requests for each cover.
  final _covers = <String, Future<File?>>{};
  Future<File?> cover(Book book, {bool large = false}) async {
    final path = book.cover(large: large);
    if (path == null) return null;
    final client = api;
    final file = local.cover(account, path);
    if (await file.exists()) return file;
    if (client == null) return null;
    return _covers.putIfAbsent(file.path, () async {
      try {
        final bytes = await client.bytes(path);
        if (bytes.isEmpty) return null;
        await file.parent.create(recursive: true);
        final temporary = File('${file.path}.tmp');
        await temporary.writeAsBytes(bytes);
        return await temporary.rename(file.path);
      } on AppError {
        return null;
      } finally {
        _covers.remove(file.path);
      }
    });
  }

  /// The book's details for offline reading, kept with the download: comics
  /// keep their page list and EPUBs their positions; a PDF's pages are its
  /// positions.
  Future<Book> _prepareDownload(Book book, MonterreyApi client) async {
    final key = account;
    final detail = book.file.isEmpty ? await client.detail(book.id) : book;
    final record = Book({
      ...detail.json,
      if (detail.comic)
        'localComicPages': (await client.pages(book.id))['pages']
      else if (!detail.pdf)
        'localPositions': (await client.positions(book.id))['positions'],
    });
    await local.cacheBook(key, record);
    return record;
  }

  /// Downloads [book] and waits for it (the reader opens it once it's here).
  Future<Book> downloadBook(Book book) async {
    final key = account;
    if (downloads.has(key, book)) {
      return withLocalState(await local.cachedBook(key, book.id) ?? book);
    }
    final client = api;
    if (client == null) throw const AppError('Sign in to download this book.');
    final cached = await local.cachedBook(key, book.id);
    if (downloads.has(key, cached ?? book)) {
      return withLocalState(cached ?? book);
    }
    final record = await _prepareDownload(book, client);
    try {
      await downloads.get(
        key,
        record,
        client,
        sessionIsCurrent: () => api == client,
      );
      if (api != client) {
        throw const AppError('Sign in again to open this book.');
      }
      if (!downloads.has(key, record)) {
        throw const AppError(
          'The downloaded file does not match the server copy. Try again.',
        );
      }
    } on AppError catch (error) {
      if (error.status == 401 && api == client) await _expire();
      rethrow;
    }
    _downloaded.add(book.id);
    notifyListeners();
    // Fetch offline art alongside the completed download.
    await Future.wait([cover(record), cover(record, large: true)]);
    return withLocalState(record);
  }

  /// Adds [book] to the download queue and returns at once (A1.6).
  Future<void> queueDownload(Book book) async {
    final key = account;
    final client = api;
    if (client == null) throw const AppError('Sign in to download this book.');
    if (downloads.has(key, book)) return;
    final record = await _prepareDownload(book, client);
    await downloads.queue(
      key,
      record,
      client,
      sessionIsCurrent: () => api == client,
    );
    unawaited(cover(record));
  }

  Future<void> pauseDownload(DownloadItem item) => downloads.pause(item.taskId);

  Future<void> resumeDownload(DownloadItem item) {
    final client = api;
    if (client == null) {
      throw const AppError('Sign in to download this book.');
    }
    return downloads.resume(item.taskId, client);
  }

  Future<void> cancelDownload(DownloadItem item) =>
      downloads.cancel(item.taskId);

  /// "Download next 3 in series": queues the next books after [book] in its
  /// series that aren't finished or here already. Returns how many were queued.
  Future<int> downloadNext(Book book, {int count = 3}) async {
    final client = api;
    if (client == null) throw const AppError('Sign in to download books.');
    if (book.series.isEmpty || book.seriesIndex == null) {
      throw const AppError('This book isn’t numbered in a series.');
    }
    final key = account;
    final candidates = await client.seriesBooks(book.series);
    final next = nextInSeries(
      book,
      candidates.map(withLocalState),
      count: count,
      skip: (other) =>
          downloads.has(key, other) || downloads.item(key, other) != null,
    );
    for (final other in next) {
      await queueDownload(other);
    }
    return next.length;
  }

  /// The storage limit for downloads in bytes (0: none).
  int storageLimit = 0;

  /// How pages turn on a tap, on this device (TAB-4).
  PageTurn pageTurn = PageTurn.slide;

  Future<void> setPageTurn(PageTurn value) async {
    if (value == pageTurn) return;
    pageTurn = value;
    notifyListeners();
    await local.setSetting(account, 'pageTurn', value.name);
  }

  /// The reader's own brightness for each page theme, on this device
  /// (TAB-7): 0 … 1 on the reader's brightness slider. A theme with none
  /// follows the system.
  Map<PageTheme, double> readerBrightness = {};

  Future<void> setReaderBrightness(PageTheme theme, double? value) async {
    if (readerBrightness[theme] == value) return;
    if (value == null) {
      readerBrightness.remove(theme);
    } else {
      readerBrightness[theme] = value;
    }
    notifyListeners();
    await local.setSetting(
      account,
      'brightness.${theme.name}',
      '${value ?? ''}',
    );
  }

  /// Whether the reader shows the time (and battery) in a corner (TAB-8).
  bool readerClock = false;

  Future<void> setReaderClock(bool value) async {
    if (value == readerClock) return;
    readerClock = value;
    notifyListeners();
    await local.setSetting(account, 'readerClock', '$value');
  }

  /// Sets the storage limit and applies it at once.
  Future<void> setStorageLimit(int bytes) async {
    storageLimit = bytes;
    await local.setSetting(account, 'storageLimit', '$bytes');
    notifyListeners();
    await keepUnderLimit();
  }

  /// Deletes downloaded finished books, oldest finished first, until the
  /// downloads fit the limit. Unfinished books are never removed.
  Future<int> keepUnderLimit() async {
    final remove = overLimit(await offlineBooks(), storageLimit);
    for (final book in remove) {
      await removeDownload(book);
    }
    return remove.length;
  }

  /// "Remove finished books": deletes the downloads of every finished book.
  Future<int> removeFinished() async {
    final finished = finishedFirst(await offlineBooks());
    for (final book in finished) {
      await removeDownload(book);
    }
    return finished.length;
  }

  Future<void> removeDownload(Book book) async {
    await downloads.remove(account, book);
    _downloaded.remove(book.id);
    notifyListeners();
  }

  Future<void> _refreshSync(String key) async {
    final request = ++_snapshotRequest;
    final snapshot = await journal.snapshot(key);
    final time = await local.setting(key, 'syncedAt');
    if (account != key || request != _snapshotRequest) return;
    _snapshot = snapshot;
    lastSyncedAt = int.tryParse(time ?? '');
    syncUpdates.value++;
    // Marks from other devices arrive with sync.
    readingMarksUpdates.value++;
  }

  Future<ReadingResume> readingResume(Book book) async {
    final fallback = _snapshot.remoteBook(book.id);
    var remote = fallback;
    final client = api;
    if (client != null) {
      try {
        final fresh = await client
            .progress(book.id)
            .timeout(const Duration(seconds: 2));
        if ((fresh['progressUpdatedAt'] as int? ?? 0) >=
            (fallback['progressUpdatedAt'] as int? ?? 0)) {
          remote = fresh;
        }
      } on AppError {
        // The cursor cache is available without the server.
      } on TimeoutException {
        // Begin reading while the network request finishes.
      }
    }
    final here = _states[book.id] ?? {};
    return chooseReadingResume(here, remote, book.pageCount);
  }

  Future<void> rememberRemote(String key, String id, Json progress) async {
    final locator = progress['locator'] as Json;
    final amount = (progress['totalProgression'] as num?)?.toDouble() ?? 0;
    final updatedAt = progress['progressUpdatedAt'] as int? ?? 0;
    await local.savePosition(key, id, locator, amount, updatedAt: updatedAt);
    _updateLocalState(key, id, {
      'locator': locator,
      'totalProgression': amount,
      'progressUpdatedAt': updatedAt,
    });
  }

  Future<void> markOpened(Book book) async {
    final key = account;
    final state = _snapshot.remoteBook(book.id);
    final updatedAt = _timestamp(
      max(
        state['openedUpdatedAt'] as int? ?? 0,
        state['statusUpdatedAt'] as int? ?? 0,
      ),
    );
    final opened = updatedAt ~/ 1000;
    await local.transaction(() async {
      await local.markOpened(key, book.id, opened);
      await journal.enqueue(
        key,
        SyncRecord(SyncKind.status, book.id, '', updatedAt, {
          'status': 'reading',
        }),
      );
      await journal.enqueue(
        key,
        SyncRecord(SyncKind.opened, book.id, '', updatedAt, {'opened': true}),
      );
    });
    _updateLocalState(key, book.id, {
      'lastOpenedAt': opened,
      'status': 'reading',
    });
    await _queued(key);
  }

  Future<void> setStatus(Book book, String status) async {
    final key = account;
    final updatedAt = _timestamp(
      _snapshot.remoteBook(book.id)['statusUpdatedAt'] as int? ?? 0,
    );
    await local.transaction(() async {
      await local.setStatus(key, book.id, status);
      await journal.enqueue(
        key,
        SyncRecord(SyncKind.status, book.id, '', updatedAt, {'status': status}),
      );
    });
    _updateLocalState(key, book.id, {'status': status});
    await _queued(key);
  }

  // Readers retain their account key even if a concurrent request expires a session.
  Future<void> savePosition(
    String key,
    String id,
    Json locator,
    double progress, {
    int after = 0,
  }) async {
    final updatedAt = _timestamp(after);
    final data = {'locator': locator, 'totalProgression': progress};
    await local.transaction(() async {
      await local.savePosition(
        key,
        id,
        locator,
        progress,
        updatedAt: updatedAt,
      );
      await journal.enqueue(
        key,
        SyncRecord(SyncKind.progress, id, '', updatedAt, data),
      );
    });
    _updateLocalState(key, id, {...data, 'progressUpdatedAt': updatedAt});
    await _queued(key);
  }

  void _updateLocalState(String key, String id, Json state) {
    if (account == key) _states[id] = {...?_states[id], ...state};
  }

  List<SyncRecord> highlights(String id) =>
      _snapshot.objects(SyncKind.highlight, bookId: id).values.toList()
        ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));

  Future<void> saveHighlight(
    Book book,
    String id,
    Json data, {
    int after = 0,
    String? accountKey,
  }) async {
    final key = accountKey ?? account;
    await journal.enqueue(
      key,
      SyncRecord(SyncKind.highlight, book.id, id, _timestamp(after), data),
    );
    await _queued(key);
  }

  /// Bookmarks and page notes. They go through the sync journal like
  /// highlights, so they reach the server and the other devices (PR-8).
  Future<List<ReadingMark>> readingMarks(
    String accountKey,
    String bookId,
  ) async {
    await _moveLocalMarks(accountKey);
    if (account != accountKey) return const [];
    return _marks(bookId).values.toList()..sort(
      (a, b) => a.createdAt != b.createdAt
          ? a.createdAt.compareTo(b.createdAt)
          : a.id.compareTo(b.id),
    );
  }

  /// Every book's highlights and page notes, for the notes page (PR-12).
  Future<Map<String, (List<SyncRecord>, List<ReadingMark>)>> allNotes() async {
    final key = account;
    await _moveLocalMarks(key);
    final out = <String, (List<SyncRecord>, List<ReadingMark>)>{};
    for (final record in _snapshot.objects(SyncKind.highlight).values) {
      out.putIfAbsent(record.bookId, () => ([], [])).$1.add(record);
    }
    for (final record in _snapshot.objects(SyncKind.mark).values) {
      final mark = readingMarkFromSync(record);
      if (mark == null || mark.kind != ReadingMarkKind.pageNote) continue;
      out.putIfAbsent(record.bookId, () => ([], [])).$2.add(mark);
    }
    return out;
  }

  /// A book's details by id: the downloaded copy's, else the server's; null
  /// when neither has it (offline, or the book was removed).
  Future<Book?> bookById(String id) async {
    final key = account;
    final cached = await local.cachedBook(key, id);
    if (cached != null) return withLocalState(cached);
    try {
      return withLocalState(await api!.detail(id));
    } catch (_) {
      return null;
    }
  }

  Map<String, ReadingMark> _marks(String bookId) {
    final marks = <String, ReadingMark>{};
    for (final record
        in _snapshot.objects(SyncKind.mark, bookId: bookId).values) {
      final mark = readingMarkFromSync(record);
      if (mark != null) marks[mark.id] = mark;
    }
    return marks;
  }

  /// Marks made before they synced were kept on the device only: queue each
  /// once, then forget the local copy.
  Future<void> _moveLocalMarks(String key) async {
    if (_movedMarks.contains(key)) return;
    final local = await this.local.localReadingMarks(key);
    for (final (bookId, mark) in local) {
      await journal.enqueue(
        key,
        SyncRecord(
          SyncKind.mark,
          bookId,
          mark.id,
          _timestamp(),
          readingMarkValue(mark.kind, mark.locator, mark.note, mark.createdAt),
        ),
      );
      await this.local.deleteReadingMark(key, bookId, mark.kind, mark.id);
    }
    _movedMarks.add(key);
    if (local.isNotEmpty) await _queued(key);
  }

  final _movedMarks = <String>{};

  Future<void> _saveMark(
    String key,
    String bookId,
    String id,
    Json value,
  ) async {
    await journal.enqueue(
      key,
      SyncRecord(SyncKind.mark, bookId, id, _timestamp(), value),
    );
    await _queued(key);
    if (account == key) readingMarksUpdates.value++;
  }

  Future<bool> toggleBookmark(
    String accountKey,
    Book book,
    Json locator,
  ) async {
    if (!hasReadingAnchor(locator)) {
      throw ArgumentError('A bookmark needs a reading position.');
    }
    await _moveLocalMarks(accountKey);
    final id = storageKey(bookmarkAnchor(book, locator));
    final existing = _marks(book.id)[id];
    await _saveMark(
      accountKey,
      book.id,
      id,
      existing != null
          ? {'kind': ReadingMarkKind.bookmark.name, 'deleted': true}
          : readingMarkValue(
              ReadingMarkKind.bookmark,
              locator,
              '',
              SyncClient.now(),
            ),
    );
    return existing == null;
  }

  Future<void> savePageNote(
    String accountKey,
    String bookId,
    Json locator,
    String text, {
    String? id,
  }) async {
    final note = text.trim();
    if (!hasReadingAnchor(locator) || note.isEmpty || note.length > 3500) {
      throw ArgumentError(
        'A page note needs a reading position and note text.',
      );
    }
    final key = id ?? newReadingMarkId();
    await _saveMark(
      accountKey,
      bookId,
      key,
      readingMarkValue(
        ReadingMarkKind.pageNote,
        locator,
        note,
        _marks(bookId)[key]?.createdAt ?? SyncClient.now(),
      ),
    );
  }

  Future<void> deleteReadingMark(
    String accountKey,
    String bookId,
    ReadingMark mark,
  ) => _saveMark(accountKey, bookId, mark.id, {
    'kind': mark.kind.name,
    'deleted': true,
  });

  Map<String, List<Book>> collections() {
    final collections = <String, List<Book>>{};
    for (final item in _snapshot.objects(SyncKind.collection).values) {
      final book = Book(item.value['book'] as Json);
      (collections[item.id] ??= []).add(withLocalState(book));
    }
    final names = collections.keys.toList()..sort();
    return {for (final name in names) name: collections[name]!};
  }

  Future<void> setCollection(
    Book book,
    String name, {
    required bool remove,
  }) async {
    final key = account;
    final previous = _snapshot.remote[(SyncKind.collection, book.id, name)];
    final updatedAt = _timestamp(previous?.updatedAt ?? 0);
    await journal.enqueue(
      key,
      SyncRecord(SyncKind.collection, book.id, name, updatedAt, {
        'deleted': remove,
        if (!remove) 'book': book.json,
      }),
    );
    await _queued(key);
  }

  Future<void> _queued(String key) async {
    if (account != key) return;
    await _refreshSync(key);
    if (account == key) _sync?.schedule();
  }
}
