import 'dart:convert';

import 'local_library.dart';
import 'models.dart';

/// What the server last answered for each shelf and series looked at, kept on
/// this device: it shows at once, and the server's next answer changes it in
/// place (B16.3).
class SavedListings {
  SavedListings(this._local, this._account, {bool Function()? keeps})
    : _keeps = keeps ?? (() => true);

  final LocalLibrary _local;
  final String Function() _account;

  /// Whether what's listed now may be kept.
  final bool Function() _keeps;

  /// How many are kept, the last used first: enough for every tab of a few
  /// libraries and the series being read, at up to 100 KB each.
  static const most = 40;
  static const _index = 'savedListings';

  /// By account, then key, as text: a listing is read afresh each time, so
  /// nothing on screen can change what's kept.
  final _kept = <String, Map<String, String>>{};
  Future<void> _writing = Future.value();

  /// Accounts whose saved listings are being removed.
  final _forgetting = <String>{};

  static String _name(String key) => 'listing $key';

  /// The listing, if it was used since the app started.
  Json? now(String key) => _read(_kept[_account()]?[key]);

  Future<Json?> find(String key) async {
    final account = _account();
    if (now(key) case final kept?) return kept;
    if (_forgetting.contains(account)) return null;
    final saved = await _local.setting(account, _name(key));
    if (saved == null || _forgetting.contains(account)) return null;
    // One saved meanwhile is newer.
    final kept = (_kept[account] ??= {}).putIfAbsent(key, () => saved);
    return _read(kept);
  }

  void save(String key, Json listing) {
    if (!_keeps()) return;
    final account = _account();
    final text = jsonEncode(listing);
    final kept = _kept[account] ??= {};
    final changed = kept.remove(key) != text;
    kept[key] = text;
    if (kept.length > most) kept.remove(kept.keys.first);
    // In turn, as each changes the list of what's kept. One that can't be
    // saved is asked for again.
    _writing = _writing
        .then((_) => _write(account, key, changed ? text : null))
        .catchError((Object _) {});
  }

  /// Forgets every listing: what may be listed has changed.
  Future<void> forget() {
    final account = _account();
    _kept.remove(account);
    _forgetting.add(account);
    return _writing = _writing
        .then((_) async {
          for (final key in _keys(await _local.setting(account, _index))) {
            await _local.removeSetting(account, _name(key));
          }
          await _local.removeSetting(account, _index);
          _forgetting.remove(account);
        })
        .catchError((Object _) {});
  }

  /// Finishes what's being saved.
  Future<void> settled() => _writing;

  Future<void> _write(String account, String key, String? text) async {
    if (text != null) await _local.setSetting(account, _name(key), text);
    final before = _keys(await _local.setting(account, _index));
    if (before.firstOrNull == key) return;
    final keys = [key, ...before.where((k) => k != key)];
    for (final old in keys.skip(most)) {
      await _local.removeSetting(account, _name(old));
    }
    await _local.setSetting(
      account,
      _index,
      jsonEncode(keys.take(most).toList()),
    );
  }

  static List<String> _keys(String? saved) {
    try {
      return (jsonDecode(saved ?? '[]') as List).cast<String>().toList();
    } catch (_) {
      return [];
    }
  }

  static Json? _read(String? saved) {
    if (saved == null) return null;
    try {
      return jsonDecode(saved) as Json;
    } catch (_) {
      return null;
    }
  }
}
