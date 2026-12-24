// Private shelves (backlog B14.10): books and libraries a reader keeps out of
// home, lists, search and history until they give their PIN. The server hides
// them in what it lists; this hides them in what the device keeps, offline too.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'api.dart';
import 'device_lock.dart';
import 'models.dart';
import 'session.dart';

/// Stands in for a private book in a reading list (the server's privateEntry).
const privateEntry = 'A private book';

class PrivateShelves extends ChangeNotifier {
  PrivateShelves(this._session, this._secure);

  final Session _session;
  final FlutterSecureStorage _secure;

  /// Face ID or a fingerprint; tests replace it.
  DeviceLock device = const DeviceLock();

  /// Whether the reader has a PIN.
  bool on = false;
  Set<String> books = const {};
  Set<int> libraries = const {};
  bool _unlocked = false;
  bool get unlocked => on && _unlocked;

  /// Unlocked while the server couldn't be reached, which doesn't know yet.
  bool _owed = false;

  /// Counts the times what may be listed changed: an answer asked for before
  /// that isn't kept.
  int changes = 0;

  /// Whether the server's lock is known to be as this device's.
  bool _agreed = false;

  /// Unlock with Face ID or a fingerprint instead of the PIN, on this device.
  bool biometric = false;

  /// Whether [book] is to be left out of what's listed now.
  bool hides(Book book) => !_unlocked && isPrivate(book);

  bool hidesId(String id) => on && !_unlocked && books.contains(id);

  bool hidesLibrary(int id) => on && !_unlocked && libraries.contains(id);

  bool holds(Book book) => books.contains(book.id);

  /// Whether [book] is private, itself or by its library, locked or not.
  bool isPrivate(Book book) =>
      on && (holds(book) || libraries.contains(book.libraryId));

  String get _pinKey => 'monterrey.private.${_session.account}';

  /// What this device last heard, always locked to begin with.
  Future<void> load() async {
    final saved = await _session.local.setting(_session.account, 'private');
    _take(saved == null ? const {} : jsonDecode(saved) as Json);
    _unlocked = _owed = _agreed = false;
    biometric =
        await _session.local.setting(_session.account, 'privateBiometric') ==
        'true';
  }

  @override
  void notifyListeners() {
    changes++;
    super.notifyListeners();
  }

  /// Whether what the server lists now may be kept on this device.
  bool get keeps => !on || (_agreed && !_unlocked);

  /// Waits until what's locked here is locked at the server too: after a start
  /// it may still be open from before.
  Future<void> agree() async {
    if (on && !_agreed) await refresh();
  }

  void _take(Json state) {
    on = state['on'] == true;
    books = {...?(state['books'] as List?)?.cast<String>()};
    libraries = {...?(state['libraries'] as List?)?.cast<int>()};
  }

  Future<void> _keep(Json state) async {
    final before = (on, unlocked, books, libraries);
    _take(state);
    if (!on) _unlocked = _owed = false;
    final (wasOn, wasUnlocked, oldBooks, oldLibraries) = before;
    if (wasOn == on &&
        wasUnlocked == unlocked &&
        setEquals(oldBooks, books) &&
        setEquals(oldLibraries, libraries)) {
      return;
    }
    if (!setEquals(oldBooks, books) || !setEquals(oldLibraries, libraries)) {
      unawaited(_session.listings.forget());
    }
    await _session.local.setSetting(
      _session.account,
      'private',
      jsonEncode({
        'on': on,
        'books': [...books],
        'libraries': [...libraries],
      }),
    );
    notifyListeners();
  }

  /// Asks the server what's private, and brings the two locks together: what
  /// is locked here is locked there, and a lock that closed there closes here.
  Future<void> refresh() async {
    final api = _session.api;
    final account = _session.account;
    if (api == null) return;
    try {
      var state = await api.private('GET');
      if (_session.account != account || _session.api != api) return;
      final open = state['unlocked'] == true;
      if (open && !_unlocked) {
        state = await api.private('POST', '/lock');
      } else if (!open && _unlocked) {
        final pin = _owed ? await _secure.read(key: _pinKey) : null;
        if (pin == null) {
          _unlocked = false;
          notifyListeners();
        } else {
          try {
            state = await api.private('POST', '/unlock', {'pin': pin});
          } on AppError catch (error) {
            if (error.unreachable) return;
            _unlocked = false; // The PIN was changed elsewhere.
            await _secure.delete(key: _pinKey);
            notifyListeners();
          }
        }
        _owed = false;
      }
      if (_session.account == account) {
        _agreed = true;
        await _keep(state);
      }
    } on AppError {
      // Offline: as last heard.
    }
  }

  /// Unlocks with the PIN, or the account's [password] when it's forgotten.
  /// Offline, the PIN is checked against the one this device remembers.
  Future<void> unlock({String? pin, String? password}) async {
    final api = _session.api;
    try {
      if (api == null) throw const AppError('', unreachable: true);
      final state = await api.private('POST', '/unlock', {
        'pin': ?pin,
        'password': ?password,
      });
      _unlocked = _agreed = true;
      _owed = false;
      if (pin != null) await _secure.write(key: _pinKey, value: pin);
      await _keep(state);
    } on AppError catch (error) {
      if (!error.unreachable) rethrow;
      final known = await _secure.read(key: _pinKey);
      if (pin == null || known == null) {
        throw const AppError(
          'Can’t reach the server to check that. Unlock here once with the PIN '
          'while you’re connected, and it works offline too.',
        );
      }
      if (pin != known) throw const AppError('That PIN isn’t right.');
      _unlocked = _owed = true;
      _agreed = false;
    }
    notifyListeners();
  }

  /// Unlocks with Face ID or a fingerprint; false when that's off, refused or
  /// not enough, and the PIN has to be asked for.
  Future<bool> unlockWithDevice() async {
    if (!biometric) return false;
    final pin = await _secure.read(key: _pinKey);
    if (pin == null) return false;
    if (!await device.ask('Unlock your private shelves', biometricOnly: true)) {
      return false;
    }
    try {
      await unlock(pin: pin);
      return true;
    } on AppError catch (error) {
      if (error.status == 403) await _secure.delete(key: _pinKey);
      return false;
    }
  }

  Future<void> lock() async {
    if (!_unlocked) return;
    // What's asked for from here on waits for the server's lock.
    _unlocked = _owed = _agreed = false;
    notifyListeners();
    try {
      await _session.api?.private('POST', '/lock');
      _agreed = true;
    } on AppError {
      // The next refresh locks it there.
    }
    unawaited(_session.keepReady());
  }

  /// Turns private shelves on, or changes the PIN given the old one.
  Future<void> setPin(String pin, {String? old, String? password}) async {
    final state = await _online.private('PUT', '', {
      'new': pin,
      'pin': ?old,
      'password': ?password,
    });
    _unlocked = _agreed = true;
    _owed = false;
    await _secure.write(key: _pinKey, value: pin);
    await _keep(state);
    notifyListeners();
  }

  Future<void> turnOff({String? pin, String? password}) async {
    final state = await _online.private('POST', '/off', {
      'pin': ?pin,
      'password': ?password,
    });
    await _secure.delete(key: _pinKey);
    await setBiometric(false);
    await _keep(state);
  }

  Future<void> mark(
    bool private, {
    Iterable<Book> books = const [],
    Iterable<int> libraries = const [],
  }) async => _keep(
    await _online.private('PATCH', '', {
      'private': private,
      'books': [for (final book in books) book.id],
      'libraries': [...libraries],
    }),
  );

  Future<void> setBiometric(bool value) async {
    biometric = value;
    notifyListeners();
    await _session.local.setSetting(
      _session.account,
      'privateBiometric',
      '$value',
    );
  }

  MonterreyApi get _online =>
      _session.api ?? (throw const AppError('Sign in again.', status: 401));
}
