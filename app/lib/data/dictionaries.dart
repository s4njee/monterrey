// Dictionaries an admin added for everyone on the server (backlog B4.6). The
// app downloads each once and keeps it, so Look up works offline. A dictionary
// is an SQLite file the server makes from a StarDict one: `entries` holds the
// words and `keys` finds them.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:sqlite3/sqlite3.dart';

import '../reader/lookup.dart';
import 'api.dart';

/// A dictionary kept on this device.
@immutable
class KeptDictionary {
  const KeptDictionary({required this.id, required this.name});
  final String id;
  final String name;

  static final _id = RegExp(r'^[0-9a-f]{16}$');

  static KeptDictionary? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'], name = raw['name'];
    if (id is! String || !_id.hasMatch(id) || name is! String) return null;
    return KeptDictionary(id: id, name: name);
  }

  Map<String, Object> toJson() => {'id': id, 'name': name};
}

/// What one dictionary says about a word.
class DictionaryResult {
  const DictionaryResult(this.dictionary, this.entries);
  final String dictionary;
  final List<({String word, String text})> entries;
}

/// The dictionaries kept on this device.
class Dictionaries extends ChangeNotifier {
  Dictionaries._();

  static final instance = Dictionaries._();

  static const _maxEntries = 8;

  Directory? _dir;
  List<KeptDictionary> _kept = const [];
  final _open = <String, Database>{};

  /// The kept dictionaries, by name.
  List<KeptDictionary> get kept => _kept;

  Future<void>? _loading;
  Future<void>? _syncing;

  /// Reads what this device kept, before the server answers (or offline).
  Future<void> load(Directory root) => _loading = _load(root);

  Future<void> _load(Directory root) async {
    final dir = Directory('${root.path}/dictionaries');
    if (_dir?.path != dir.path) _closeAll();
    _dir = dir;
    _kept = const [];
    try {
      final index = File('${dir.path}/index.json');
      if (await index.exists()) {
        _kept = [
          for (final raw in jsonDecode(await index.readAsString()) as List)
            ?KeptDictionary.fromJson(raw),
        ].where((d) => File(_path(d.id)).existsSync()).toList();
      }
    } catch (_) {
      // A damaged index: the next sync writes it again.
    }
    notifyListeners();
  }

  String _path(String id) => '${_dir!.path}/$id.sqlite';

  /// Matches the server's list: downloads new ones once and drops removed
  /// ones. Keeps what it has when the server can't be reached.
  Future<void> sync(MonterreyApi api) =>
      _syncing ??= _sync(api).whenComplete(() => _syncing = null);

  Future<void> _sync(MonterreyApi api) async {
    await _loading;
    final dir = _dir;
    if (dir == null) return;
    try {
      final listed = [
        for (final raw
            in ((await api.dictionaries())['dictionaries'] as List? ?? []))
          ?KeptDictionary.fromJson(raw),
      ];
      await dir.create(recursive: true);
      final kept = <KeptDictionary>[];
      for (final d in listed) {
        final file = File(_path(d.id));
        if (!await file.exists()) {
          // Whole or not at all: a cut-off file would be kept for good.
          final part = File('${file.path}.part');
          try {
            await api.saveTo('/api/dictionaries/${d.id}', part);
            await part.rename(file.path);
          } catch (_) {
            continue; // tried again at the next sync
          }
        }
        kept.add(d);
      }
      final ids = {for (final d in kept) d.id};
      for (final id in _open.keys.where((id) => !ids.contains(id)).toList()) {
        _open.remove(id)?.close();
      }
      await for (final entry in dir.list()) {
        final name = entry.uri.pathSegments.last;
        if (name != 'index.json' && !ids.contains(name.split('.').first)) {
          await entry.delete();
        }
      }
      final json = jsonEncode(kept);
      await File('${dir.path}/index.json').writeAsString(json);
      final changed = json != jsonEncode(_kept);
      _kept = kept;
      if (changed) notifyListeners();
    } catch (_) {
      // Offline, or a server from before B4.6: keep what we have.
    }
  }

  /// What each kept dictionary says about [term], leaving out those without it.
  List<DictionaryResult> lookUp(String term) {
    final forms = dictionaryForms(term);
    final results = <DictionaryResult>[];
    for (final d in _kept) {
      try {
        final db = _open[d.id] ??= sqlite3.open(
          _path(d.id),
          mode: OpenMode.readOnly,
        );
        for (final form in forms) {
          final rows = db.select(
            'SELECT e.word, e.body FROM keys k JOIN entries e ON e.id = k.entry '
            'WHERE k.key = ? ORDER BY k.entry LIMIT $_maxEntries',
            [form],
          );
          if (rows.isEmpty) continue;
          results.add(
            DictionaryResult(d.name, [
              for (final row in rows)
                (word: row['word'] as String, text: row['body'] as String),
            ]),
          );
          break;
        }
      } catch (_) {
        // A damaged file: the others still answer.
      }
    }
    return results;
  }

  void _closeAll() {
    for (final db in _open.values) {
      db.close();
    }
    _open.clear();
  }

  @visibleForTesting
  void clearForTest() {
    _closeAll();
    _dir = null;
    _kept = const [];
  }
}
