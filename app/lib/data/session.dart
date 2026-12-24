import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter/foundation.dart' show protected, setEquals;
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_web_auth_2/flutter_web_auth_2.dart';
import 'package:material_ui/material_ui.dart';

import '../reader/lookup.dart';
import '../reader/reading_place.dart';
import '../reader/tap_zones.dart';
import '../theme/accent.dart';
import 'addresses.dart';
import 'api.dart';
import 'decades.dart';
import 'device_lock.dart';
import 'device_name.dart';
import 'device_power.dart';
import 'dictionaries.dart';
import 'download_policy.dart';
import 'downloads.dart';
import 'filters.dart';
import 'keep_ready.dart';
import 'local_library.dart';
import 'models.dart';
import 'personal.dart';
import 'private_shelves.dart';
import 'reading_defaults.g.dart';
import 'reading_marks.dart';
import 'reading_session.dart';
import 'reading_settings.dart';
import 'reading_sync.dart';
import 'saved_server.dart';
import 'series.dart';
import 'server_fonts.dart';
import 'saved_listings.dart';
import 'sync_client.dart';
import 'sync_journal.dart';
import 'words.dart';
import '../reader/reading_aids.dart' show ReadingAids;

/// A book's own reading settings (B3.6), null once given up, when they were
/// changed and whether the server has yet to hear.
typedef _OwnReading = ({ReadingSettings? settings, int at, bool dirty});

/// The book ids the server takes.
final _serverId = RegExp(r'^[a-zA-Z0-9_-]{1,80}$');

/// The book to go on with. Tells its listeners each time it's set, also to
/// null again: "nothing" is news to a widget that still shows a book.
class ContinueReading extends ChangeNotifier {
  Book? _book;
  Book? get value => _book;
  set value(Book? book) {
    _book = book;
    notifyListeners();
  }
}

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

  /// What the reader keeps private (B14.10).
  late final private = PrivateShelves(this, _secure);

  /// Whether the app asks for the device's passcode before it opens (B14.10).
  late final appLock = AppLock(local);
  SyncClient? _sync;
  SyncSnapshot _snapshot = SyncSnapshot({}, []);
  int _snapshotRequest = 0;
  int _issuedAt = 0;
  int? _deviceId;

  /// This device's name on the server (PR-3): its model unless renamed.
  String? deviceName;
  int? lastSyncedAt;
  int get pendingChanges => _snapshot.pending.length;

  /// Counts the times something the reader keeps changed, here or by sync, and
  /// the syncs that finished, changed or not.
  final syncUpdates = ValueNotifier(0);
  final syncsDone = ValueNotifier(0);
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

  /// The clock the schedule reads; tests set it.
  DateTime Function() clock = DateTime.now;
  Timer? _scheduleTick;

  /// The reading settings in effect now: a schedule sets the page theme and
  /// warmth by time of day (B3.8). Listeners hear when the schedule switches.
  ReadingSettings get readingNow {
    if (eInk) return reading.withOwn(ownReading).onEInk;
    _watchSchedule();
    return reading.inEffect(clock()).withOwn(ownReading);
  }

  /// Settings of the books that have their own (B3.6), by book. One without
  /// settings was given up here and waits for the server to hear.
  Map<String, _OwnReading> _ownReading = {};

  /// The settings of the open book, or null when it follows the reader's.
  ReadingSettings? get ownReading =>
      _ownReading[_openBooks.lastOrNull]?.settings;

  /// The settings a change on the open page starts from: the reader's, or
  /// what the book shows when it has its own.
  ReadingSettings get readingHere => ownReading == null
      ? reading
      : reading.inEffect(clock()).withOwn(ownReading);

  /// Changes the settings from the open page: the book's when it has its own,
  /// or else the reader's. A schedule is always the reader's.
  Future<void> setReadingHere(ReadingSettings value) async {
    final own = ownReading;
    if (own == null) return setReading(value);
    final before = readingHere;
    if (value.themeSchedule != before.themeSchedule) {
      await setReading(reading.withSchedule(value.themeSchedule));
    }
    final next = own.changedBy(before, value);
    if (next != own) await keepOwnReading(next);
  }

  /// Gives the open book [settings] of its own, or with null none.
  Future<void> keepOwnReading(ReadingSettings? settings) async {
    final id = _openBooks.lastOrNull;
    if (id == null) return;
    final at = _timestamp(_ownReading[id]?.at ?? 0);
    _ownReading[id] = (settings: settings, at: at, dirty: true);
    notifyListeners();
    await _storeOwnReading(account);
    unawaited(syncReading());
  }

  Future<void> _storeOwnReading(String key) => local.setSetting(
    key,
    'ownReading',
    jsonEncode({
      for (final MapEntry(key: id, value: own) in _ownReading.entries)
        id: {
          'settings': ?own.settings?.toJson(),
          'at': own.at,
          if (own.dirty) 'dirty': true,
        },
    }),
  );

  /// Takes newer settings of books from the server, then sends those changed
  /// here. The newest edit of a book's wins.
  Future<void> _syncOwnReading(MonterreyApi client, String key) async {
    final theirs = await client.items('reading', deleted: true);
    if (api != client || account != key) return;
    var changed = false;
    for (final item in theirs) {
      final id = item['id'] as String;
      final at = item['updatedAt'] as int, value = item['value'] as Json;
      final mine = _ownReading[id];
      if (at <= (mine?.at ?? 0)) continue;
      if (value['deleted'] == true) {
        if (_ownReading.remove(id) != null) changed = true;
        continue;
      }
      _ownReading[id] = (
        settings: ReadingSettings.fromJson(
          value,
          version: ReadingDefaults.version,
        ),
        at: at,
        dirty: false,
      );
      changed = true;
    }
    for (final id in _ownReading.keys.toList()) {
      final own = _ownReading[id]!;
      // Books of other catalogs can have ids the server doesn't take.
      if (!own.dirty || !_serverId.hasMatch(id)) continue;
      await client.putItem('reading', id, own.settings?.toJson(), at: own.at);
      if (api != client || account != key) return;
      if (_ownReading[id]?.at != own.at) continue;
      changed = true;
      if (own.settings == null) {
        _ownReading.remove(id);
      } else {
        _ownReading[id] = (settings: own.settings, at: own.at, dirty: false);
      }
    }
    if (!changed) return;
    await _storeOwnReading(key);
    notifyListeners();
  }

  /// Notifies at the schedule's next switch, checking at least each minute
  /// so a device that slept catches up.
  void _watchSchedule() {
    final schedule = reading.themeSchedule;
    if (schedule == null || _scheduleTick != null) return;
    final now = clock();
    final next = schedule.nextChange(now);
    var wait = const Duration(minutes: 1);
    if (next != null && next.difference(now) < wait) {
      wait = next.difference(now) + const Duration(milliseconds: 500);
    }
    _scheduleTick = Timer(wait, () {
      _scheduleTick = null;
      if (reading.themeSchedule == schedule &&
          schedule.isNight(clock()) != schedule.isNight(now)) {
        notifyListeners();
      } else if (hasListeners) {
        _watchSchedule();
      }
    });
  }

  /// Learned reading speed; 250 until the server has measured enough pages.
  double wordsPerMinute = 250;
  final List<Json> _speedSamples = [];
  Set<String> _downloaded = {};
  Map<String, Json> _states = {};

  String get account => accountKey(server, _userId);

  /// The other servers signed in to (B12.5), the last one used first.
  List<SavedServer> get others => List.unmodifiable(_others);
  List<SavedServer> _others = const [];
  Future<void>? _sendingOthers;
  bool get authenticated => api != null;
  bool downloaded(Book book) => _downloaded.contains(book.id);

  /// The book the home screen's widget offers (B12.7); null when signed out.
  final continueReading = ContinueReading();

  Book withLocalState(Book book) => book.withState(
    _snapshot.mergedBook(book.id, {...book.state, ...?_states[book.id]}),
  );

  int _timestamp([int after = 0]) =>
      _issuedAt = max(SyncClient.now(), max(_issuedAt + 1, after + 1));

  Future<bool> syncNow({bool flushProgress = false}) async {
    unawaited(syncReading());
    unawaited(_sendOthers());
    if (api case final client?) {
      unawaited(ServerFonts.instance.sync(client));
      unawaited(Dictionaries.instance.sync(client));
    }
    return _sync?.run(flushProgress: flushProgress) ?? false;
  }

  @override
  void dispose() {
    _watch?.cancel();
    _scheduleTick?.cancel();
    _sync?.close();
    api?.close();
    syncUpdates.dispose();
    continueReading.dispose();
    syncsDone.dispose();
    readingMarksUpdates.dispose();
    private.dispose();
    appLock.dispose();
    downloads.dispose();
    super.dispose();
  }

  Future<void> initialize() async {
    startupError = null;
    try {
      final raw = await _secure.read(key: _sessionKey);
      if (raw != null) {
        final saved = jsonDecode(raw) as Json;
        _others = [
          for (final other in saved['others'] as List? ?? const [])
            SavedServer.fromJson(other as Json),
        ];
        if (saved['server'] != null) await _use(SavedServer.fromJson(saved));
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

  /// The server in use, as it's saved.
  SavedServer? get current => switch (server) {
    final server? => SavedServer(
      server: server,
      away: away,
      id: _userId,
      username: username,
      token: _token,
      deviceId: _deviceId,
      deviceName: deviceName,
      mayDownload: mayDownload,
    ),
    null => null,
  };

  /// Takes up [saved] as the server in use; without a token, it asks to sign in.
  Future<void> _use(SavedServer saved) async {
    server = saved.server;
    away = saved.away;
    active = server;
    _probedAt = null;
    username = saved.username;
    _userId = saved.id;
    _token = saved.token;
    _deviceId = saved.deviceId;
    deviceName = saved.deviceName;
    mayDownload = saved.mayDownload;
    if (_token != null && _userId != null) {
      await loadAccount();
      _setApi();
    }
  }

  /// Uses another of the servers signed in to. The one in use stays signed in,
  /// with its downloads and unsent changes.
  Future<void> switchTo(SavedServer other) async {
    if (!_others.contains(other)) return;
    _leave();
    _others = [..._others]..remove(other);
    await _use(other);
    await _persist();
    _watchNetwork();
    notifyListeners();
    unawaited(chooseAddress(force: true));
    unawaited(_sendOthers());
  }

  /// Asks for another server to sign in to, beside the one in use.
  Future<void> addServer() async {
    _leave();
    await _persist();
    notifyListeners();
    unawaited(_sendOthers());
  }

  /// Puts the server in use with the others, unless the person signed out of it,
  /// and leaves none in use.
  void _leave() {
    if (current case final current?
        when current.token != null || signedOutReason != null) {
      _others = [current, ..._others];
    }
    _sync?.close();
    _sync = null;
    api?.close();
    api = null;
    _watch?.cancel();
    _watch = null;
    _speedSamples.clear();
    signedOutReason = null;
    server = away = active = null;
    _userId = _deviceId = null;
    username = _token = deviceName = null;
    continueReading.value = null;
  }

  /// What [other] still has to send.
  Future<int> pendingFor(SavedServer other) async =>
      (await journal.pending(other.account)).length;

  /// Sends what the other servers' books still have to send. One that can't be
  /// reached keeps it for the next time.
  Future<void> _sendOthers() => _sendingOthers ??= () async {
    for (final other in others) {
      final token = other.token;
      if (token == null || await pendingFor(other) == 0) continue;
      final address = await firstAnswering([
        other.server,
        ?other.away,
      ], healthy);
      if (address == null) continue;
      final client = MonterreyApi(
        address,
        token: token,
        onUnauthorized: () => unawaited(_signedOutElsewhere(other)),
      );
      final sync = SyncClient(
        account: other.account,
        api: client,
        journal: journal,
        deviceId: other.deviceId,
        onChanged: (_) async {},
      );
      await sync.run(flushProgress: true);
      sync.close();
      client.close();
    }
  }().catchError((Object _) {}).whenComplete(() => _sendingOthers = null);

  Future<void> _signedOutElsewhere(SavedServer other) async {
    final at = _others.indexOf(other);
    if (at < 0) return;
    _others = [..._others]..[at] = other.signedOut();
    await _persist().catchError((Object _) {});
    notifyListeners();
  }

  Future<void> _persist() {
    final current = this.current;
    final data = current == null && _others.isEmpty
        ? null
        : jsonEncode({
            ...?current?.toJson(),
            if (_others.isNotEmpty)
              'others': [for (final other in _others) other.toJson()],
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

  /// Signs in with a password, and a [code] when the server asked for one by
  /// refusing with [MonterreyApi.codeNeeded] (B14.3). [deviceName] is what this
  /// device was called before, if it had a name.
  Future<void> signIn(
    String name,
    String password, {
    String? code,
    String? deviceName,
  }) async {
    final login = MonterreyApi(active ?? server!);
    try {
      final model = deviceName ?? await deviceModel();
      final Json result;
      try {
        result = await login.login(
          name.trim(),
          password,
          deviceName: model,
          code: code,
        );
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
      await _signedIn(result, model);
    } finally {
      login.close();
    }
  }

  /// What the server's single sign-on provider is called, or empty (B14.3).
  Future<String> provider() async {
    final client = MonterreyApi(active ?? server!);
    try {
      return await client.provider();
    } on AppError {
      return '';
    } finally {
      client.close();
    }
  }

  /// Shows a page in the system's browser until it leads back to the app, and
  /// gives back the address it led to; tests replace it.
  Future<String> Function(Uri page) browse = _browse;

  static const _scheme = 'dev.monterrey.monterrey';

  static Future<String> _browse(Uri page) =>
      FlutterWebAuth2.authenticate(url: '$page', callbackUrlScheme: _scheme);

  /// Signs in with the server's provider, such as Authentik, in the system's
  /// browser. False when the person closed it.
  Future<bool> signInWithProvider() async {
    final client = MonterreyApi(active ?? server!);
    try {
      // The code that comes back is worth nothing without this secret.
      final random = Random.secure();
      final verifier = base64Url
          .encode([for (var i = 0; i < 32; i++) random.nextInt(256)])
          .replaceAll('=', '');
      final challenge = base64Url
          .encode(sha256.convert(ascii.encode(verifier)).bytes)
          .replaceAll('=', '');
      final String back;
      try {
        back = await browse(
          client
              .endpoint('/api/auth/oidc')
              .replace(
                queryParameters: {
                  'redirect': '$_scheme://signed-in',
                  'challenge': challenge,
                },
              ),
        );
      } on PlatformException catch (error) {
        if (error.code == 'CANCELED') return false;
        throw const AppError('The browser could not open. Try again.');
      }
      final model = await deviceModel();
      final result = await client.finishProviderSignIn(
        Uri.parse(back).queryParameters['code'] ?? '',
        verifier,
        deviceName: model,
      );
      await _signedIn(result, model);
      return true;
    } finally {
      client.close();
    }
  }

  Future<void> _signedIn(Json result, String model) async {
    signedOutReason = null;
    final user = result['user'] as Json;
    _userId = user['id'] as int;
    username = user['username'] as String;
    mayDownload = user['canDownload'] != false;
    signedOutReason = null;
    _token = result['token'] as String;
    _deviceId = (result['device'] as Json?)?['id'] as int?;
    deviceName = (result['device'] as Json?)?['name'] as String? ?? model;
    // Signed in to again from Add a server: one entry is enough.
    _others = [
      for (final other in _others)
        if (other.account != account) other,
    ];
    await loadAccount();
    await _persist();
    _setApi();
    notifyListeners();
  }

  /// Whose invite [link] is (B14.2): a reader's name, or null when the person
  /// chooses one.
  Future<String?> readInvite(String link) =>
      _withInvite(link, (server, invite) async {
        final who = await server.join(invite);
        return who['new'] == true ? null : who['username'] as String;
      });

  /// Accepts the invite in [link] and signs in to its server.
  Future<void> join(String link, String name, String password) =>
      _withInvite(link, (client, invite) async {
        final model = await deviceModel();
        final result = await client.join(
          invite,
          username: name.trim(),
          password: password,
          deviceName: model,
        );
        // One this device was signed out of keeps its unsent changes.
        if (server != client.server) _leave();
        server = active = client.server;
        away = null;
        await _signedIn(result, model);
      });

  Future<T> _withInvite<T>(
    String link,
    Future<T> Function(MonterreyApi, String invite) act,
  ) async {
    final parts = inviteLink(link);
    if (parts == null) {
      throw const AppError(
        'That isn’t an invite link. Copy all of it, up to the end of the '
        'letters after the #.',
      );
    }
    final client = MonterreyApi(serverAddress(parts.address));
    try {
      return await act(client, parts.invite);
    } finally {
      client.close();
    }
  }

  /// Whether the account may keep copies of books on this device (B14.2). Asked
  /// again each time the app starts.
  bool mayDownload = true;

  /// Whether the server emails books to Kindles (B12.3), once it has said so.
  bool sendsToKindle = false;

  Future<void> _learnAccess(MonterreyApi client) async {
    sendsToKindle = false;
    unawaited(
      client.kindle().then((kindle) {
        if (api == client) sendsToKindle = kindle['from'] != '';
      }, onError: (Object _) {}), // an older server
    );
    try {
      final may = (await client.me())['canDownload'] != false;
      if (api != client || may == mayDownload) return;
      mayDownload = may;
      await _persist();
      notifyListeners();
    } catch (_) {} // as last heard
  }

  void _checkMayDownload() {
    if (!mayDownload) {
      throw const AppError(
        'Your account can’t download books, and the app reads this one from a '
        'copy. Read it in a browser instead.',
        status: 403,
      );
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
      quiet: bookOpen,
      saving: _savingPower,
      onChanged: (changed) => _synced(key, changed),
    )..schedule(Duration.zero);
    unawaited(syncReading());
    unawaited(ServerFonts.instance.sync(client));
    unawaited(Dictionaries.instance.sync(client));
    unawaited(_nameDevice(client));
    unawaited(_learnAccess(client));
  }

  /// Books open: the next one opens before the last one has closed.
  /// The books on screen, the newest last: one opens before the last closes.
  final _openBooks = <String>[];
  bool get bookOpen => _openBooks.isNotEmpty;
  bool _savingPower = false;

  /// A book opened or closed: with one open, the server is asked less often
  /// (B16.9).
  void readingBook(String id, bool open) {
    open ? _openBooks.add(id) : _openBooks.remove(id);
    _sync?.quiet = bookOpen;
    if (!open) {
      _sync?.schedule(_sync!.interval);
      return;
    }
    unawaited(
      savingPower().then((saving) {
        _savingPower = saving;
        _sync?.saving = saving;
      }),
    );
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

  /// Everything signed in to the account (B12.6). Picks up this device's new name
  /// when it was renamed somewhere else.
  Future<List<Json>> devices() async {
    final client = _account();
    final devices = await client.devices();
    final name =
        devices.where((d) => d['current'] == true).firstOrNull?['name']
            as String?;
    if (name != null && name != deviceName && api == client) {
      deviceName = name;
      await _persist();
      notifyListeners();
    }
    return devices;
  }

  /// Renames another of the account's devices; [renameDevice] is for this one.
  Future<void> renameOtherDevice(int id, String input) {
    final name = fitDeviceName(input);
    if (name.isEmpty) throw const AppError('Enter a name for the device.');
    return _account().renameDevice(id, name);
  }

  Future<void> signOutDevice(int id) => _account().signOutDevice(id);

  MonterreyApi _account() =>
      api ?? (throw const AppError('Your session expired. Sign in again.'));

  /// Changes the password, then signs this device straight back in: the server
  /// signs out every session and device, so only the others need to sign in again.
  Future<void> changePassword(String current, String next) async {
    final client = api;
    final name = username;
    if (client == null || name == null) {
      throw const AppError('Your session expired. Sign in again.');
    }
    final device = deviceName;
    final reply = await client.changePassword(current, next);
    // Our old token is revoked too. Stop syncing with it, and clear it so its late 401s
    // (see _setApi) don't sign out the session we are about to create.
    _sync?.close();
    _sync = null;
    _token = null;
    try {
      if (reply != null) {
        await _signedIn(reply, device ?? await deviceModel());
      } else {
        await signIn(name, next, deviceName: device);
      }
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
    continueReading.value = null;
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

  /// Reads what this device keeps for [account].
  @protected
  Future<void> loadAccount() async {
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
    await private.load();
    final savedTheme = await local.setting(key, 'theme');
    theme = ThemeMode.values.firstWhere(
      (mode) => mode.name == savedTheme,
      orElse: () => ThemeMode.system,
    );
    accent = AppAccent.byName(await local.setting(key, 'accent'));
    unawaited(ServerFonts.instance.load(local.directory));
    unawaited(Dictionaries.instance.load(local.directory));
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
    final own = await local.setting(key, 'ownReading');
    _ownReading = {
      if (own != null)
        for (final MapEntry(key: id, :value)
            in (jsonDecode(own) as Json).cast<String, Json>().entries)
          id: (
            settings: value['settings'] == null
                ? null
                : ReadingSettings.fromJson(
                    value['settings'] as Json,
                    version: ReadingDefaults.version,
                  ),
            at: value['at'] as int,
            dirty: value['dirty'] == true,
          ),
    };
    wordsPerMinute =
        double.tryParse(await local.setting(key, 'wpm') ?? '') ?? 250;
    storageLimit =
        int.tryParse(await local.setting(key, 'storageLimit') ?? '') ?? 0;
    _pageTurn = PageTurn.values
        .asNameMap()[await local.setting(key, 'pageTurn')];
    rulerLines = (int.tryParse(await local.setting(key, 'ruler') ?? '') ?? 0)
        .clamp(0, ReadingAids.rulerMost);
    autoScroll = await local.setting(key, 'autoScroll') == 'true';
    scrollSpeed =
        (int.tryParse(await local.setting(key, 'scrollSpeed') ?? '') ??
                ReadingAids.usualSpeed)
            .clamp(1, ReadingAids.speeds);
    eInk = await local.setting(key, 'eInk') == 'true';
    eInkRefresh =
        int.tryParse(await local.setting(key, 'eInkRefresh') ?? '') ??
        eInkRefreshes[2];
    followBoldText = await local.setting(key, 'followBoldText') != 'false';
    readerBrightness = {
      for (final theme in PageTheme.values)
        if (double.tryParse(
              await local.setting(key, 'brightness.${theme.name}') ?? '',
            )
            case final double level)
          theme: level.clamp(0, 1),
    };
    readerClock = await local.setting(key, 'readerClock') == 'true';
    readerFooter = FooterChoice.byName(
      await local.setting(key, 'readerFooter'),
    );
    volumeTurns = await local.setting(key, 'volumeTurns') == 'true';
    tapZones =
        TapZones.values.asNameMap()[await local.setting(key, 'tapZones')] ??
        TapZones.sides;
    keepWords = await local.setting(key, 'keepWords') == 'true';
    looksBack = await local.setting(key, 'looksBack') == 'true';
    downloadsNext = await local.setting(key, 'downloadsNext') != 'false';
    _ready = {
      for (final json in await _savedList(key, 'keepReady'))
        ?ReadySource.fromJson(json as Json),
    };
    _notReady = {
      for (final id in await _savedList(key, 'keepReady.not')) id as String,
    };
    _readyAt = null;
    final order = await local.setting(key, 'collectionOrder');
    collectionOrder = order == null
        ? const []
        : (jsonDecode(order) as List).cast<String>();
    final names = await local.setting(key, 'colorNames');
    colorNames = names == null
        ? const {}
        : (jsonDecode(names) as Json).cast<String, String>();
    translateService = TranslateService.byName(
      await local.setting(key, 'translateService'),
    );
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
              unawaited(keepReady());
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
      try {
        await _syncOwnReading(client, key);
      } on AppError {
        // A server from before B3.6, or offline: kept for the next sync.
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

  /// The downloaded books to list, without those kept private while that's locked.
  Future<List<Book>> offlineBooks() async => [
    for (final book in await _everyDownload())
      if (!private.hides(book)) book,
  ];

  Future<List<Book>> _everyDownload() async => [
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
  Future<File?> cover(Book book, {bool large = false}) =>
      coverAt(book.cover(large: large));

  /// The cover at a [path] of the server's, such as a library's own.
  Future<File?> coverAt(String? path) async {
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

  /// Takes in a book uploaded from this device as [id] (B11.3): what was read
  /// and noted before it had a server goes with it, and [file] becomes its
  /// download when the server's is the same.
  Future<Book> adoptUpload(
    String id,
    File file, {
    List<SyncRecord> notes = const [],
    Json state = const {},
    Map<String, String> settings = const {},
  }) async {
    final key = account;
    final client = api;
    if (client == null) throw const AppError('Sign in again.', status: 401);
    final detail = await client.detail(id);
    final before = await local.cachedBook(key, id);
    final record = await _prepareDownload(detail, client);
    final copy = local.download(key, record);
    if (!downloads.has(key, record) && record.size == await file.length()) {
      await copy.parent.create(recursive: true);
      final temporary = await file.copy('${copy.path}.tmp');
      await temporary.rename(copy.path);
    }
    if (downloads.has(key, record)) {
      _downloaded.add(id);
    } else if (before == null) {
      // A record alone isn't a download.
      await local.forgetDownload(key, record);
    }
    await local.transaction(() async {
      for (final note in notes) {
        await journal.enqueue(
          key,
          SyncRecord(note.kind, id, note.id, note.updatedAt, note.value),
        );
      }
      // Unless this account has read it here since.
      final read = state['progressUpdatedAt'] as int? ?? 0;
      if (state['locator'] case final Json locator
          when read > (_states[id]?['progressUpdatedAt'] as int? ?? 0)) {
        await local.savePosition(
          key,
          id,
          locator,
          (state['totalProgression'] as num?)?.toDouble() ?? 0,
          updatedAt: read,
        );
      }
      for (final MapEntry(key: name, :value) in settings.entries) {
        if (await local.setting(key, name) == null) {
          await local.setSetting(key, name, value);
        }
      }
    });
    if (account == key) _states = await local.states(key);
    await _queued(key);
    notifyListeners();
    return withLocalState(detail);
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
    _checkMayDownload();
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

  /// Adds [book] to the download queue and returns at once (A1.6). With
  /// [wifiOnly] it waits for Wi-Fi.
  Future<void> queueDownload(Book book, {bool wifiOnly = false}) async {
    final key = account;
    final client = api;
    if (client == null) throw const AppError('Sign in to download this book.');
    if (!wifiOnly && _notReady.remove(book.id)) await _saveNotReady(key);
    if (downloads.has(key, book)) return;
    _checkMayDownload();
    final record = await _prepareDownload(book, client);
    await downloads.queue(
      key,
      record,
      client,
      sessionIsCurrent: () => api == client,
      wifiOnly: wifiOnly,
    );
    unawaited(cover(record));
  }

  /// Queues every one of [books] that isn't here or in the queue already, for a
  /// series, a list or books chosen on a shelf. Returns how many were queued.
  Future<int> downloadAll(Iterable<Book> books) async {
    final key = account;
    var queued = 0;
    for (final book in books) {
      if (downloaded(book) || downloads.item(key, book) != null) continue;
      await queueDownload(book);
      queued++;
    }
    return queued;
  }

  /// The kind of library [book] is in: books, comics or manga. As last heard
  /// from the server, so it's known offline too.
  Future<String> kindOf(Book book) async =>
      (await savedLibraries())
          .where((l) => l.id == book.libraryId)
          .firstOrNull
          ?.kind ??
      (book.comic ? 'comics' : 'books');

  Future<List<LibrarySummary>> savedLibraries() async {
    final saved = await local.setting(account, 'libraries');
    if (saved == null || saved.isEmpty) return const [];
    final all = (jsonDecode(saved) as List).cast<Json>();
    return [
      for (final library in all.map(LibrarySummary.fromJson))
        if (!private.hidesLibrary(library.id)) library,
    ];
  }

  /// What to read after [book] (B10.2), in [order]: the query of the listing it
  /// was opened from (a decade, a reading list), or '' for its series. Without
  /// the server, the next that's downloaded.
  Future<Book?> nextBook(Book book, String order) async {
    try {
      final client = api;
      if (client == null) throw const AppError('', unreachable: true);
      final next = await client.next(book.id, order);
      return next == null ? null : withLocalState(next);
    } on AppError catch (error) {
      if (!error.unreachable) return null;
    }
    final here = await offlineBooks();
    final query = Uri(query: order).queryParameters;
    if (query['list'] case final id?) {
      final list = await savedList(id);
      final ids = [for (final entry in list?.items ?? const []) entry.bookId];
      final at = ids.indexOf(book.id);
      if (at < 0) return null;
      final byId = {for (final b in here) b.id: b};
      return ids.skip(at + 1).map((id) => byId[id]).nonNulls.firstOrNull;
    }
    if (query['decade'] case final decade?) {
      final choice = (decade: decade, year: int.tryParse(query['year'] ?? ''));
      final books = here.where((b) => inDecade(b, choice)).toList()
        ..sort(query['sort'] == 'grouped' ? bySeries : byCoverDate);
      final at = books.indexWhere((b) => b.id == book.id);
      return at < 0 ? null : books.skip(at + 1).firstOrNull;
    }
    return nextOf(book, here, await kindOf(book));
  }

  /// Whether the next book comes down on Wi-Fi as one is being read, on this
  /// device (B10.2).
  bool downloadsNext = true;

  Future<void> setDownloadsNext(bool value) async {
    if (value == downloadsNext) return;
    downloadsNext = value;
    notifyListeners();
    await local.setSetting(account, 'downloadsNext', '$value');
  }

  /// Queues what comes after [book], which is being read from this device, to
  /// come down on Wi-Fi.
  Future<void> prepareNext(Book book, String order) async {
    if (!downloadsNext || !downloaded(book) || api == null) return;
    final next = await nextBook(book, order);
    if (next == null ||
        next.status == 'finished' ||
        downloaded(next) ||
        downloads.item(account, next) != null) {
      return;
    }
    await queueDownload(next, wifiOnly: true);
  }

  Set<ReadySource> _ready = {};

  /// Books taken off this device by hand: they aren't brought back by themselves.
  Set<String> _notReady = {};
  DateTime? _readyAt;
  Future<void>? _readying;
  bool _readyAgain = false;

  /// The sources that had books to list while private shelves were locked, by
  /// [PrivateShelves.changes] then (B14.10).
  (int, Set<ReadySource>) _readySeen = (0, const {});

  /// What has its next few books kept ready on this device (B12.4). While
  /// private shelves are locked, only what's known not to be private.
  List<ReadySource> get readySources {
    final (changes, seen) = _readySeen;
    final locked = private.on && !private.unlocked;
    return [
      for (final source in _ready)
        if (!locked || changes == private.changes && seen.contains(source))
          source,
    ];
  }

  bool keepsReady(ReadySource source) => _ready.contains(source);

  Future<void> setKeepsReady(ReadySource source, bool keep) async {
    final key = account;
    if (keep) {
      _ready.add(source);
      // Asked for anew, so books removed before may come back.
      _notReady.clear();
      await _saveNotReady(key);
    } else {
      _ready.remove(source);
    }
    notifyListeners();
    await _saveReady(key);
    if (keep) await keepReady();
  }

  Future<List<dynamic>> _savedList(String key, String name) async {
    try {
      return jsonDecode(await local.setting(key, name) ?? '[]') as List;
    } on FormatException {
      return const [];
    }
  }

  Future<void> _saveReady(String key) => local.setSetting(
    key,
    'keepReady',
    jsonEncode([for (final source in _ready) source.json]),
  );

  Future<void> _saveNotReady(String key) =>
      local.setSetting(key, 'keepReady.not', jsonEncode([..._notReady]));

  Future<void> _notReadyAgain(String bookId) async {
    if (_ready.isNotEmpty && _notReady.add(bookId)) {
      await _saveNotReady(account);
    }
  }

  /// Queues the next few books of everything kept ready, to come down on Wi-Fi
  /// (B12.4). What doesn't fit the storage limit waits until there's room.
  Future<void> keepReady() {
    if (_ready.isEmpty || api == null) return Future.value();
    if (_readying case final running?) {
      _readyAgain = true;
      return running;
    }
    return _readying = () async {
      do {
        _readyAgain = false;
        await _keepReady();
      } while (_readyAgain);
    }().whenComplete(() => _readying = null);
  }

  Future<void> _keepReady() async {
    final client = api;
    final key = account;
    if (client == null) return;
    bool current() => api == client && account == key;
    try {
      // Finished downloads make room by themselves, so only the rest count.
      var used = 0;
      final counted = <String>{};
      void count(Book book) {
        if (counted.add(book.id)) used += book.size;
      }

      for (final book in await _everyDownload()) {
        if (book.status != 'finished') count(book);
      }
      for (final item in downloads.items(key)) {
        final queued = await local.cachedBook(key, item.bookId);
        if (queued != null) count(queued);
      }
      final changes = private.changes;
      final seen = <ReadySource>{};
      for (final source in [..._ready]) {
        final List<Book> books;
        try {
          books = await _readyBooks(source, client);
        } on AppError catch (error) {
          if (error.status != 404) rethrow;
          if (!current()) return;
          // All of it may only be private, and locked (B14.10).
          if (private.on && !private.unlocked) continue;
          // The series or list has gone.
          _ready.remove(source);
          await _saveReady(key);
          notifyListeners();
          continue;
        }
        if (private.keeps && books.isNotEmpty) seen.add(source);
        for (final book in booksToKeepReady(books, source.kind)) {
          if (!current()) return;
          if (!_ready.contains(source)) break;
          if (downloaded(book) ||
              _notReady.contains(book.id) ||
              downloads.item(key, book) != null) {
            continue;
          }
          final detail = book.size > 0 ? book : await client.detail(book.id);
          if (storageLimit > 0 && used + detail.size > storageLimit) break;
          await queueDownload(detail, wifiOnly: true);
          count(detail);
        }
      }
      if (current()) {
        _readyAt = clock();
        if (private.changes == changes) _readySeen = (changes, seen);
      }
    } on AppError {
      // Without the server, the next sync tries again.
      if (current()) _readyAt = null;
    }
  }

  /// [source]'s books in the order they're read, as they stand here.
  Future<List<Book>> _readyBooks(
    ReadySource source,
    MonterreyApi client,
  ) async {
    final books = switch (source.kind) {
      ReadyKind.series => (await client.seriesDetail(source.id)).items,
      ReadyKind.list => [
        for (final entry in (await client.list(source.id)).items) ?entry.book,
      ],
      ReadyKind.collection => [...?collections()[source.id]]..sort(bySeries),
      ReadyKind.shelf => await _shelfBooks(source.id, client),
    };
    return [for (final book in books) withLocalState(book)];
  }

  /// A shelf's books, series by series unless it has an order of its own that
  /// doesn't change as books are read.
  Future<List<Book>> _shelfBooks(String query, MonterreyApi client) async {
    final shelf = ShelfChoice.fromQuery(query);
    final books = <Book>[];
    String? cursor;
    for (var page = 0; page < 5; page++) {
      final response = await client.books(
        filters: shelf.filters,
        status: shelf.status.isEmpty ? null : shelf.status,
        library: shelf.library,
        query: shelf.search.isEmpty ? null : shelf.search,
        decade: shelf.decade,
        year: shelf.year,
        sort: switch (shelf.sort) {
          final sort? when {'title', 'author', 'published'}.contains(sort) =>
            sort,
          _ => 'grouped',
        },
        cursor: cursor,
      );
      books.addAll([
        for (final json in (response['items'] as List? ?? []).cast<Json>())
          Book(json),
      ]);
      cursor = response['nextCursor'] as String?;
      if (cursor == null || cursor.isEmpty) break;
    }
    return books;
  }

  /// A reading list, kept for reading offline.
  Future<ReadingList> readingList(String id) async {
    final key = account;
    try {
      final client = api;
      if (client == null) throw const AppError('Sign in again.', status: 401);
      final list = await client.list(id);
      await keepList(list);
      return list;
    } on AppError catch (error) {
      final saved = error.unreachable && account == key
          ? await savedList(id)
          : null;
      if (saved == null) rethrow;
      return saved;
    }
  }

  Future<void> keepList(ReadingList list) =>
      local.setSetting(account, 'list.${list.id}', jsonEncode(list.json));

  Future<ReadingList?> savedList(String id) async {
    final saved = await local.setting(account, 'list.$id');
    if (saved == null || saved.isEmpty) return null;
    final json = jsonDecode(saved) as Json;
    final items = [
      for (final item in (json['items'] as List? ?? []).cast<Json>())
        _hidesEntry(item)
            ? {'bookId': item['bookId'], 'series': privateEntry, 'book': null}
            : item,
    ];
    final next = json['continue'];
    return ReadingList({
      ...json,
      'items': items,
      if (next is Json && private.hides(Book(next))) 'continue': null,
    });
  }

  bool _hidesEntry(Json item) => switch (item['book']) {
    final Json book => private.hides(Book(book)),
    _ => private.hidesId(item['bookId'] as String? ?? ''),
  };

  /// What the server last listed, to show before it answers again. Nothing is
  /// kept while private shelves are unlocked, as it would show once they're
  /// locked again (B14.10).
  late final listings = SavedListings(
    local,
    () => account,
    keeps: () => private.keeps,
  );

  static String _seriesKey(String id) => 'series $id';

  /// The series as last seen here, with what's been read since.
  Future<SeriesDetail?> savedSeries(String id) async {
    final saved = await listings.find(_seriesKey(id));
    if (saved == null) return null;
    final series = SeriesDetail(saved);
    return series.withBooks([
      for (final book in series.items) withLocalState(book),
    ]);
  }

  /// A series with what's read here, sent or not. Offline, its downloads.
  Future<SeriesDetail> seriesDetail(String id) async {
    try {
      final client = api;
      if (client == null) throw const AppError('Sign in again.', status: 401);
      await private.agree();
      final before = private.changes;
      final series = await client.seriesDetail(id);
      if (private.changes == before) {
        listings.save(_seriesKey(id), series.json);
      }
      return series.withBooks([
        for (final book in series.items) withLocalState(book),
      ]);
    } on AppError catch (error) {
      if (!error.unreachable) rethrow;
      final books = [
        for (final book in await offlineBooks())
          if (book.seriesId == id) book,
      ];
      if (books.isEmpty) rethrow;
      final library = (await savedLibraries())
          .where((l) => l.id == books.first.libraryId)
          .firstOrNull;
      return seriesFrom(
        books,
        library?.name ?? '',
        library?.kind ?? await kindOf(books.first),
      );
    }
  }

  Future<void> pauseDownload(DownloadItem item) => downloads.pause(item.taskId);

  Future<void> resumeDownload(DownloadItem item) {
    final client = api;
    if (client == null) {
      throw const AppError('Sign in to download this book.');
    }
    return downloads.resume(item.taskId, client);
  }

  Future<void> cancelDownload(DownloadItem item) async {
    await _notReadyAgain(item.bookId);
    await downloads.cancel(item.taskId);
  }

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
  PageTurn get pageTurn => _pageTurn ?? PageTurn.slide;
  PageTurn? _pageTurn;

  /// How an EPUB's do (B3.12). They turned at once before there was a choice,
  /// and still do until it's made: the slide holds a tap for a moment.
  PageTurn get epubTurn => _pageTurn ?? PageTurn.none;

  /// Lines the reading ruler shows, on this device; 0 for none (B3.11).
  int rulerLines = 0;

  Future<void> setRulerLines(int value) async {
    if (value == rulerLines) return;
    rulerLines = value;
    notifyListeners();
    await local.setSetting(account, 'ruler', '$value');
  }

  /// Whether scrolled pages offer to scroll by themselves, on this device, and
  /// how fast.
  bool autoScroll = false;
  int scrollSpeed = ReadingAids.usualSpeed;

  Future<void> setAutoScroll(bool value) async {
    if (value == autoScroll) return;
    autoScroll = value;
    notifyListeners();
    await local.setSetting(account, 'autoScroll', '$value');
  }

  Future<void> setScrollSpeed(int value) async {
    if (value == scrollSpeed) return;
    scrollSpeed = value;
    notifyListeners();
    await local.setSetting(account, 'scrollSpeed', '$value');
  }

  /// Whether this device has an e-ink screen (B12.7): nothing moves, and
  /// everything is black on white.
  bool eInk = false;

  Future<void> setEInk(bool value) async {
    if (value == eInk) return;
    eInk = value;
    notifyListeners();
    await local.setSetting(account, 'eInk', '$value');
  }

  /// The choices for [eInkRefresh].
  static const eInkRefreshes = [0, 1, 5, 10, 20];

  /// How many page turns before the whole screen is redrawn, to clear what
  /// earlier pages left behind; 0 for never.
  int eInkRefresh = eInkRefreshes[2];

  Future<void> setEInkRefresh(int value) async {
    if (value == eInkRefresh) return;
    eInkRefresh = value;
    notifyListeners();
    await local.setSetting(account, 'eInkRefresh', '$value');
  }

  /// Whether books follow the system's Bold Text, on this device (B3.2).
  bool followBoldText = true;

  Future<void> setFollowBoldText(bool value) async {
    if (value == followBoldText) return;
    followBoldText = value;
    notifyListeners();
    await local.setSetting(account, 'followBoldText', '$value');
  }

  Future<void> setPageTurn(PageTurn value) async {
    if (value == _pageTurn) return;
    _pageTurn = value;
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

  /// What the reader's footer says about the place in the book (B4.5); null
  /// until the reader picks.
  FooterChoice? readerFooter;

  Future<void> setReaderFooter(FooterChoice value) async {
    if (value == readerFooter) return;
    readerFooter = value;
    notifyListeners();
    await local.setSetting(account, 'readerFooter', value.name);
  }

  /// Whether the volume buttons turn pages on Android (B5.2).
  bool volumeTurns = false;

  Future<void> setVolumeTurns(bool value) async {
    if (value == volumeTurns) return;
    volumeTurns = value;
    notifyListeners();
    await local.setSetting(account, 'volumeTurns', '$value');
  }

  /// What a tap at the sides of a page does, on this device (B5.3).
  TapZones tapZones = TapZones.sides;

  Future<void> setTapZones(TapZones value) async {
    if (value == tapZones) return;
    tapZones = value;
    notifyListeners();
    await local.setSetting(account, 'tapZones', value.name);
  }

  /// Whether looked-up words are kept, on this device (B4.7): off until the
  /// reader turns it on.
  bool keepWords = false;

  Future<void> setKeepWords(bool value) async {
    if (value == keepWords) return;
    keepWords = value;
    notifyListeners();
    await local.setSetting(account, 'keepWords', '$value');
  }

  /// Whether the library shows a few past highlights each day (B7.7), off until
  /// the reader turns it on.
  bool looksBack = false;

  Future<void> setLooksBack(bool value) async {
    if (value == looksBack) return;
    looksBack = value;
    notifyListeners();
    await local.setSetting(account, 'looksBack', '$value');
  }

  /// The service the reader agreed to send text to (B4.6); null asks first.
  TranslateService? translateService;

  Future<void> setTranslateService(TranslateService? value) async {
    if (value == translateService) return;
    translateService = value;
    notifyListeners();
    await local.setSetting(account, 'translateService', value?.name ?? '');
  }

  /// Sets the storage limit and applies it at once.
  Future<void> setStorageLimit(int bytes) async {
    storageLimit = bytes;
    await local.setSetting(account, 'storageLimit', '$bytes');
    notifyListeners();
    await keepUnderLimit();
    unawaited(keepReady());
  }

  /// Deletes downloaded finished books, oldest finished first, until the
  /// downloads fit the limit. Unfinished books are never removed.
  Future<int> keepUnderLimit() async {
    final remove = overLimit(await _everyDownload(), storageLimit);
    for (final book in remove) {
      await removeDownload(book);
    }
    return remove.length;
  }

  /// "Remove finished books": deletes the downloads of every finished book.
  Future<int> removeFinished() async {
    final finished = finishedFirst(await _everyDownload());
    for (final book in finished) {
      await removeDownload(book);
    }
    return finished.length;
  }

  Future<void> removeDownload(Book book) async {
    if (withLocalState(book).status != 'finished') {
      await _notReadyAgain(book.id);
    }
    await downloads.remove(account, book);
    _downloaded.remove(book.id);
    notifyListeners();
  }

  /// A sync that brought nothing leaves what's on the screen alone (B16.9).
  Future<void> _synced(String key, bool changed) async {
    if (changed) {
      await _refreshSync(key);
    } else if (account == key) {
      lastSyncedAt = SyncClient.now();
    }
    if (account != key) return;
    syncsDone.value++;
    // New volumes, and books finished on another device.
    final last = _readyAt;
    if (last == null ||
        clock().difference(last).abs() >= const Duration(minutes: 15)) {
      unawaited(keepReady());
    }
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

  /// Where to open [book] by what's known here, or null if it hasn't been
  /// read here.
  ReadingResume? resumeHere(Book book) {
    final here = _states[book.id];
    return here?['locator'] is Map
        ? chooseReadingResume(
            here!,
            _snapshot.remoteBook(book.id),
            book.pageCount,
          )
        : null;
  }

  Future<ReadingResume> readingResume(Book book) async {
    final here = {...?_states[book.id]};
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
    return chooseReadingResume(here, remote, book.pageCount);
  }

  /// The book being read, kept so that an app the system closed opens on the
  /// same page (B16.6); null once it's left.
  Future<void> keepOpen(
    String key,
    Book? book, {
    String order = '',
    bool stream = false,
  }) => local.setSetting(
    key,
    'openBook',
    book == null
        ? ''
        : jsonEncode({'id': book.id, 'order': order, 'stream': stream}),
  );

  /// Takes the book left open, once: one that can't be opened again must not
  /// stop the app from starting.
  Future<({Book book, String order, bool stream})?> takeOpen() async {
    final key = account;
    final saved = await local.setting(key, 'openBook');
    if (saved == null || saved.isEmpty) return null;
    await keepOpen(key, null);
    final json = jsonDecode(saved) as Json;
    final book = await bookById(json['id'] as String);
    if (book == null || private.hides(book)) return null;
    return (
      book: book,
      order: json['order'] as String? ?? '',
      stream: json['stream'] == true,
    );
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
    if (account == key) continueReading.value = book;
    await _queued(key);
  }

  Future<void> setStatus(Book book, String status) =>
      setStatuses([book], status);

  /// Marks [books]: 'reading', 'want', 'finished', 'stopped', or '' for not
  /// started. The server keeps the dates in the reader's diary.
  Future<void> setStatuses(Iterable<Book> books, String status) async {
    final key = account;
    await local.transaction(() async {
      for (final book in books) {
        final updatedAt = _timestamp(
          _snapshot.remoteBook(book.id)['statusUpdatedAt'] as int? ?? 0,
        );
        await local.setStatus(key, book.id, status);
        await journal.enqueue(
          key,
          SyncRecord(SyncKind.status, book.id, '', updatedAt, {
            'status': status,
          }),
        );
      }
    });
    for (final book in books) {
      _updateLocalState(key, book.id, {'status': status});
    }
    await _queued(key);
    unawaited(keepReady());
  }

  /// The reader's rating (0 for none) and private review of a book (B10.8).
  Review review(String bookId) {
    final value = _snapshot
        .objects(SyncKind.review, bookId: bookId)
        .values
        .firstOrNull
        ?.value;
    return (
      rating: value?['rating'] as int? ?? 0,
      text: value?['text'] as String? ?? '',
    );
  }

  Future<void> saveReview(Book book, Review review) =>
      _saveDiary(SyncKind.review, book.id, '', {
        'rating': review.rating,
        'text': review.text.trim(),
        if (review.rating == 0 && review.text.trim().isEmpty) 'deleted': true,
      });

  /// Each time a book was read, latest first. The server keeps them as the
  /// book's status changes.
  List<Reading> readings(String bookId) =>
      [
        for (final record
            in _snapshot.objects(SyncKind.reading, bookId: bookId).values)
          Reading.fromJson(record.id, record.value),
      ]..sort(
        (a, b) => (b.endedAt ?? b.startedAt ?? 0).compareTo(
          a.endedAt ?? a.startedAt ?? 0,
        ),
      );

  Future<void> saveReading(Book book, Reading reading) =>
      _saveDiary(SyncKind.reading, book.id, reading.id, reading.value);

  Future<void> deleteReading(Book book, Reading reading) =>
      _saveDiary(SyncKind.reading, book.id, reading.id, {'deleted': true});

  Future<void> _saveDiary(
    SyncKind kind,
    String bookId,
    String id,
    Json value,
  ) async {
    final key = account;
    final before = _snapshot.remote[(kind, bookId, id)]?.updatedAt ?? 0;
    await journal.enqueue(
      key,
      SyncRecord(kind, bookId, id, _timestamp(before), value),
    );
    await _queued(key);
  }

  /// Keeps time spent reading for the reader's statistics (B10.9), and sends it
  /// with the next sync. The same sitting is sent again as it grows.
  Future<void> saveSitting(String key, String bookId, Sitting sitting) async {
    if (sitting.seconds < leastSessionSeconds) return;
    await journal.enqueue(
      key,
      SyncRecord(SyncKind.session, bookId, sitting.id, _timestamp(), {
        'day': sitting.day,
        'seconds': sitting.seconds.round(),
        'pages': sitting.pages,
      }),
    );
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

  /// Every book's bookmarks, newest first, for the comic bookmarks page (B8.9).
  Future<Map<String, List<ReadingMark>>> allBookmarks() async {
    await _moveLocalMarks(account);
    final hidden = await hiddenIds();
    final out = <String, List<ReadingMark>>{};
    for (final record in _snapshot.objects(SyncKind.mark).values) {
      final mark = readingMarkFromSync(record);
      if (mark == null || mark.kind != ReadingMarkKind.bookmark) continue;
      if (hidden.contains(record.bookId)) continue;
      out.putIfAbsent(record.bookId, () => []).add(mark);
    }
    for (final marks in out.values) {
      marks.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    }
    return out;
  }

  /// A bookmarked comic page's small picture (B8.9): the one kept on this
  /// device, else the server's, kept from then on. Null when neither can be
  /// had: a bookmark made on another device, read offline.
  Future<Uint8List?> bookmarkPicture(Book book, int page) async {
    final file = local.bookmarkPicture(account, book.id, page);
    try {
      if (await file.exists()) return await file.readAsBytes();
    } catch (_) {
      // Fetched again below.
    }
    final api = this.api;
    if (api == null || !book.comic || page < 1) return null;
    try {
      final bytes = await api.bytes(
        '${api.bookPath(book.id)}/pages/${page - 1}?w=160',
      );
      await keepBookmarkPicture(book, page, bytes);
      return bytes;
    } catch (_) {
      return null;
    }
  }

  Future<bool> hasBookmarkPicture(Book book, int page) =>
      local.bookmarkPicture(account, book.id, page).exists();

  Future<void> keepBookmarkPicture(Book book, int page, Uint8List bytes) async {
    final file = local.bookmarkPicture(account, book.id, page);
    await file.parent.create(recursive: true);
    await file.writeAsBytes(bytes, flush: true);
  }

  /// The private books this device knows of, while they're locked. A library's
  /// are told by the details kept of them.
  Future<Set<String>> hiddenIds() async {
    if (!private.on || private.unlocked) return const {};
    return {
      ...private.books,
      if (private.libraries.isNotEmpty)
        for (final book in await local.downloadRecords(account))
          if (private.hides(book)) book.id,
    };
  }

  /// Every book's highlights and page notes, for the notes page (PR-12).
  Future<Map<String, (List<SyncRecord>, List<ReadingMark>)>> allNotes() async {
    final key = account;
    await _moveLocalMarks(key);
    final hidden = await hiddenIds();
    final out = <String, (List<SyncRecord>, List<ReadingMark>)>{};
    for (final record in _snapshot.objects(SyncKind.highlight).values) {
      if (hidden.contains(record.bookId)) continue;
      out.putIfAbsent(record.bookId, () => ([], [])).$1.add(record);
    }
    for (final record in _snapshot.objects(SyncKind.mark).values) {
      final mark = readingMarkFromSync(record);
      if (mark == null || mark.kind != ReadingMarkKind.pageNote) continue;
      if (hidden.contains(record.bookId)) continue;
      out.putIfAbsent(record.bookId, () => ([], [])).$2.add(mark);
    }
    return out;
  }

  /// The kept words (B4.7), newest first.
  List<KeptWord> words() =>
      [
        for (final record in _snapshot.objects(SyncKind.word).values)
          if (!private.hidesId(record.bookId)) ?KeptWord.fromSync(record),
      ]..sort(
        (a, b) => a.createdAt != b.createdAt
            ? b.createdAt.compareTo(a.createdAt)
            : a.word.compareTo(b.word),
      );

  /// Keeps a word once for its book: a card being learnt isn't started again.
  Future<void> keepWord(
    String bookId,
    String word, {
    String meaning = '',
    String sentence = '',
    String language = '',
  }) async {
    final id = wordId(word);
    final record = _snapshot.objects(
      SyncKind.word,
      bookId: bookId,
    )[(SyncKind.word, bookId, id)];
    final old = record == null ? null : KeptWord.fromSync(record);
    if (old != null) {
      if (old.meaning.isEmpty && meaning.isNotEmpty) {
        await saveWord(old.copyWith(meaning: _capped(meaning)));
      }
      return;
    }
    final now = SyncClient.now();
    await saveWord(
      KeptWord(
        bookId: bookId,
        id: id,
        word: word,
        meaning: _capped(meaning),
        sentence: sentence,
        language: language,
        due: now,
        createdAt: now,
      ),
    );
  }

  static String _capped(String meaning) =>
      meaning.length <= 4000 ? meaning : '${meaning.substring(0, 3999)}…';

  Future<void> saveWord(KeptWord word) =>
      _saveWord(word.bookId, word.id, word.value);

  Future<void> forgetWord(KeptWord word) =>
      _saveWord(word.bookId, word.id, {'deleted': true});

  Future<void> _saveWord(String bookId, String id, Json value) async {
    final key = account;
    await journal.enqueue(
      key,
      SyncRecord(SyncKind.word, bookId, id, _timestamp(), value),
    );
    await _queued(key);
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

  static const _aboutBooks = 'aboutBooks';

  /// Those of [ids] whose details are kept here: downloads, and books asked
  /// about before for the Notes page.
  Future<Map<String, Book>> keptBooks(Iterable<String> ids) async {
    final wanted = ids.toSet();
    final saved = await local.setting(account, _aboutBooks);
    return {
      if (saved != null && saved.isNotEmpty)
        for (final json in (jsonDecode(saved) as List).cast<Json>())
          if (Book(json) case final book when wanted.contains(book.id))
            book.id: withLocalState(book),
      for (final book in await local.downloadRecords(account))
        if (wanted.contains(book.id)) book.id: withLocalState(book),
    };
  }

  /// Asks the server about [ids], a few at a time, and keeps the answers. Books
  /// it can't tell of are left out.
  Future<Map<String, Book>> askBooks(List<String> ids) async {
    final key = account;
    final client = api;
    final found = <String, Book>{};
    if (client == null) return found;
    final waiting = ids.iterator;
    Future<void> ask() async {
      while (waiting.moveNext()) {
        final id = waiting.current;
        try {
          found[id] = await client.detail(id);
        } on AppError catch (error) {
          if (error.unreachable) return;
        }
      }
    }

    await Future.wait([for (var i = 0; i < 4; i++) ask()]);
    if (found.isNotEmpty && account == key) {
      final saved = await local.setting(key, _aboutBooks);
      await local.setSetting(
        key,
        _aboutBooks,
        jsonEncode([
          if (saved != null && saved.isNotEmpty)
            for (final json in (jsonDecode(saved) as List).cast<Json>())
              if (!found.containsKey(json['id'])) json,
          for (final book in found.values) book.json,
        ]),
      );
    }
    return {
      for (final MapEntry(:key, :value) in found.entries)
        key: withLocalState(value),
    };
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

  /// Adds a bookmark at [locator], or removes those on the page being shown,
  /// [page]: a bigger screen can hold several of a smaller one's.
  Future<bool> toggleBookmark(
    String accountKey,
    Book book,
    Json locator, {
    ShownPage? page,
  }) async {
    if (!hasReadingAnchor(locator)) {
      throw ArgumentError('A bookmark needs a reading position.');
    }
    await _moveLocalMarks(accountKey);
    final id = storageKey(bookmarkAnchor(book, locator));
    final existing = [
      for (final mark in _marks(book.id).values)
        if (mark.kind == ReadingMarkKind.bookmark &&
            (mark.id == id || markShown(page, mark.locator)))
          mark,
    ];
    if (existing.isEmpty) {
      await _saveMark(
        accountKey,
        book.id,
        id,
        readingMarkValue(
          ReadingMarkKind.bookmark,
          locator,
          '',
          SyncClient.now(),
        ),
      );
    }
    for (final mark in existing) {
      await deleteReadingMark(accountKey, book.id, mark);
    }
    return existing.isEmpty;
  }

  /// Names a bookmark; an empty [name] takes the name away.
  Future<void> nameBookmark(
    String accountKey,
    String bookId,
    ReadingMark mark,
    String name,
  ) => _saveMark(
    accountKey,
    bookId,
    mark.id,
    readingMarkValue(mark.kind, mark.locator, name.trim(), mark.createdAt),
  );

  Future<void> savePageNote(
    String accountKey,
    String bookId,
    Json locator,
    String text, {
    String? id,
    List<String>? tags,
  }) async {
    final note = text.trim();
    if (!hasReadingAnchor(locator) || note.isEmpty || note.length > 4000) {
      throw ArgumentError(
        'A page note needs a reading position and note text.',
      );
    }
    final key = id ?? newReadingMarkId();
    final before = _marks(bookId)[key];
    await _saveMark(
      accountKey,
      bookId,
      key,
      readingMarkValue(
        ReadingMarkKind.pageNote,
        locator,
        note,
        before?.createdAt ?? SyncClient.now(),
        tags: tags ?? before?.tags ?? const [],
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

  /// The reader's collections in their own order; those without a place come
  /// last, by name.
  Map<String, List<Book>> collections() {
    final collections = <String, List<Book>>{};
    for (final item in _snapshot.objects(SyncKind.collection).values) {
      final book = Book(item.value['book'] as Json);
      if (private.hides(book)) continue;
      (collections[item.id] ??= []).add(withLocalState(book));
    }
    int place(String name) {
      final at = collectionOrder.indexOf(name);
      return at < 0 ? collectionOrder.length : at;
    }

    final names = collections.keys.toList()
      ..sort((a, b) {
        final order = place(a) - place(b);
        return order != 0 ? order : a.toLowerCase().compareTo(b.toLowerCase());
      });
    return {for (final name in names) name: collections[name]!};
  }

  /// The order of the collections (B10.7), as last heard from the server.
  List<String> collectionOrder = const [];

  Future<void> refreshCollectionOrder() async {
    final key = account;
    final client = api;
    if (client == null) return;
    try {
      final item = (await client.items('collections')).firstOrNull;
      final order = ((item?['value'] as Json?)?['order'] as List? ?? [])
          .cast<String>();
      if (account == key) await _keepOrder(order);
    } on AppError {
      // Offline, or an older server: the kept order stands.
    }
  }

  Future<void> _keepOrder(List<String> order) async {
    collectionOrder = order;
    await local.setSetting(account, 'collectionOrder', jsonEncode(order));
  }

  /// What the reader calls the highlight colours (B7.3), as last heard from the
  /// server. Those left out keep their own names.
  Map<String, String> colorNames = const {};

  Future<void> refreshColorNames() async {
    final key = account;
    final client = api;
    if (client == null) return;
    try {
      final item = (await client.items('colors')).firstOrNull;
      final names = ((item?['value'] as Json?)?['names'] as Json? ?? {})
          .cast<String, String>();
      if (account == key) await _keepColorNames(names);
    } on AppError {
      // Offline, or an older server: the kept names stand.
    }
  }

  Future<void> _keepColorNames(Map<String, String> names) async {
    colorNames = names;
    await local.setSetting(account, 'colorNames', jsonEncode(names));
  }

  /// Without a server, the names stay on this device.
  Future<void> nameColors(Map<String, String> names) async {
    if (api == null) return _keepColorNames(names);
    await _online((client) async {
      await client.putItem('colors', 'names', {'names': names});
      await _keepColorNames(names);
    });
  }

  Future<void> orderCollections(List<String> names) async {
    await _online((client) async {
      await client.putItem('collections', 'order', {'order': names});
      await _keepOrder(names);
    });
  }

  /// Renames a collection; one called [to] already takes its books in.
  Future<void> renameCollection(String name, String to) async {
    await _online((client) => client.renameCollection(name, to));
    final kept = ReadySource(ReadyKind.collection, name, name);
    if (_ready.remove(kept)) {
      _ready.add(ReadySource(ReadyKind.collection, to, to));
      await _saveReady(account);
    }
    await refreshCollectionOrder();
  }

  Future<void> deleteCollection(String name) async {
    await _online((client) => client.deleteCollection(name));
    if (_ready.remove(ReadySource(ReadyKind.collection, name, name))) {
      await _saveReady(account);
    }
    await refreshCollectionOrder();
  }

  /// Does [action] on the server once what's waiting here has been sent, then
  /// takes in what it changed.
  Future<void> _online(Future<void> Function(MonterreyApi) action) async {
    final client = api;
    if (client == null || !await syncNow()) {
      throw const AppError(
        'Connect to your server to change this.',
        unreachable: true,
      );
    }
    await action(client);
    await syncNow();
  }

  Future<void> setCollection(Book book, String name, {required bool remove}) =>
      setCollectionFor([book], name, remove: remove);

  Future<void> setCollectionFor(
    Iterable<Book> books,
    String name, {
    required bool remove,
  }) async {
    final key = account;
    await local.transaction(() async {
      for (final book in books) {
        final previous = _snapshot.remote[(SyncKind.collection, book.id, name)];
        final updatedAt = _timestamp(previous?.updatedAt ?? 0);
        await journal.enqueue(
          key,
          SyncRecord(SyncKind.collection, book.id, name, updatedAt, {
            'deleted': remove,
            if (!remove) 'book': book.json,
          }),
        );
      }
    });
    await _queued(key);
  }

  Future<void> _queued(String key) async {
    if (account != key) return;
    await _refreshSync(key);
    if (account == key) _sync?.schedule();
  }
}
