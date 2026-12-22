// Fonts an admin uploaded for everyone on the server (backlog B3.9). The app
// downloads each once and keeps it, so a book reads in it offline too.
//
// Readium only loads fonts from the app's own assets, so each platform makes
// the kept files answer as assets under [ServerFont.assetPath] (the channel
// dev.monterrey/fonts): Android 11 and later adds them to the app's assets
// (MainActivity), and iOS to the main bundle's lookups (AppDelegate). Older
// Android reads such a book in the default font.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'api.dart';

/// A font from the server, as kept on this device.
@immutable
class ServerFont {
  const ServerFont({
    required this.id,
    required this.family,
    required this.format,
  });

  final String id;

  /// The name readers see.
  final String family;

  /// ttf, otf or woff2.
  final String format;

  /// The family the book's pages and the app's lists use: unique, so it
  /// can't clash with a book's own fonts.
  String get cssFamily => cafeFontFamily(id);

  String get fileName => '$id.$format';

  /// The Flutter asset path the book's pages load it from (see above).
  String get assetPath => 'cafe-fonts/$fileName';

  static ServerFont? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'], family = raw['family'], format = raw['format'];
    if (id is! String || !_id.hasMatch(id) || family is! String) return null;
    if (format is! String || !const {'ttf', 'otf', 'woff2'}.contains(format)) {
      return null;
    }
    return ServerFont(id: id, family: family, format: format);
  }

  Map<String, Object> toJson() => {
    'id': id,
    'family': family,
    'format': format,
  };
}

final _id = RegExp(r'^[0-9a-f]{16}$');

/// The id in a `server:<id>` font choice, if it is one.
String? serverFontId(Object? choice) {
  if (choice is! String || !choice.startsWith('server:')) return null;
  final id = choice.substring('server:'.length);
  return _id.hasMatch(id) ? id : null;
}

String cafeFontFamily(String id) => 'cafe-font-$id';

/// The fonts kept on this device.
class ServerFonts extends ChangeNotifier {
  ServerFonts._();

  static final instance = ServerFonts._();

  Directory? _dir;
  List<ServerFont> _fonts = const [];
  final _loaded = <String>{};

  /// The kept fonts, by family.
  List<ServerFont> get fonts => _fonts;

  ServerFont? byId(String? id) =>
      id == null ? null : _fonts.where((f) => f.id == id).firstOrNull;

  bool _servable = false;

  /// The kept fonts a book's pages can load: none where the platform can't
  /// add them to the app's assets.
  List<ServerFont> get servable => _servable ? _fonts : const [];

  static const _channel = MethodChannel('dev.monterrey/fonts');

  /// Reads what this device kept, before the server answers (or offline).
  Future<void> load(Directory root) => _loading = _load(root);

  Future<void>? _loading;
  Future<void>? _syncing;

  Future<void> _load(Directory root) async {
    final dir = _dir = Directory('${root.path}/fonts');
    try {
      _servable =
          await _channel.invokeMethod<bool>('serve', {'dir': dir.path}) ??
          false;
    } catch (_) {
      // No platform side: uploaded fonts aren't offered.
      _servable = false;
    }
    try {
      final index = File('${dir.path}/index.json');
      if (await index.exists()) {
        _fonts = [
          for (final raw in jsonDecode(await index.readAsString()) as List)
            ?ServerFont.fromJson(raw),
        ].where((f) => File(_path(f)).existsSync()).toList();
        await _register();
        notifyListeners();
      }
    } catch (_) {
      // A damaged index: the next sync writes it again.
    }
  }

  String _path(ServerFont f) => '${_dir!.path}/${f.fileName}';

  /// Matches the server's list: downloads new fonts once and drops removed
  /// ones. Keeps what it has when the server can't be reached.
  Future<void> sync(MonterreyApi api) =>
      _syncing ??= _sync(api).whenComplete(() => _syncing = null);

  Future<void> _sync(MonterreyApi api) async {
    await _loading;
    final dir = _dir;
    if (dir == null) return;
    try {
      final listed = [
        for (final raw in ((await api.fonts())['fonts'] as List? ?? []))
          ?ServerFont.fromJson(raw),
      ];
      await dir.create(recursive: true);
      final kept = <ServerFont>[];
      for (final font in listed) {
        final file = File(_path(font));
        if (!await file.exists()) {
          try {
            final data = await api.bytes('/api/fonts/${font.id}');
            // Whole or not at all: a cut-off file would be kept for good.
            final part = File('${file.path}.part');
            await part.writeAsBytes(data, flush: true);
            await part.rename(file.path);
          } catch (_) {
            continue; // tried again at the next sync
          }
        }
        kept.add(font);
      }
      final ids = {for (final f in kept) f.id};
      await for (final entry in dir.list()) {
        final name = entry.uri.pathSegments.last;
        if (name != 'index.json' && !ids.contains(name.split('.').first)) {
          await entry.delete();
        }
      }
      await File('${dir.path}/index.json')
          .writeAsString(jsonEncode([for (final f in kept) f.toJson()]));
      final changed =
          jsonEncode([for (final f in kept) f.toJson()]) !=
          jsonEncode([for (final f in _fonts) f.toJson()]);
      _fonts = kept;
      await _register();
      if (changed) notifyListeners();
    } catch (_) {
      // Offline, or a server from before B3.9: keep what we have.
    }
  }

  /// Loads TrueType and OpenType files into Flutter, for the font list and
  /// line measuring. (Flutter can't read WOFF2; the book still can.)
  Future<void> _register() async {
    for (final font in _fonts) {
      if (font.format == 'woff2' || _loaded.contains(font.id)) continue;
      try {
        final bytes = await File(_path(font)).readAsBytes();
        final loader = FontLoader(font.cssFamily)
          ..addFont(Future.value(ByteData.sublistView(bytes)));
        await loader.load();
        _loaded.add(font.id);
      } catch (_) {}
    }
  }

  @visibleForTesting
  void replaceForTest(
    Directory dir,
    List<ServerFont> fonts, {
    bool servable = true,
  }) {
    _dir = dir;
    _fonts = fonts;
    _servable = servable;
  }
}
