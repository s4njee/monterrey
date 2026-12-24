import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'page_files.dart';

/// Puts the app's styles and scripts into books on iOS, where Readium's plugin
/// doesn't. The plugin reads its own script from the app's bundle when the
/// first book opens; AppDelegate.swift answers with the file written here.
class IosPageScript {
  IosPageScript({
    AssetBundle? assets,
    this.channel = const MethodChannel('dev.monterrey/fonts'),
    this.directory = getApplicationSupportDirectory,
  }) : assets = assets ?? rootBundle;

  static final instance = IosPageScript();

  /// The plugin's script, as Flutter names it.
  static const tools =
      'packages/flutter_readium/assets/helpers/flutterReadiumTools.js';

  final AssetBundle assets;
  final MethodChannel channel;
  final Future<Directory> Function() directory;
  Future<bool>? _ready;

  /// Whether the script is in place. Await it before a book's view is made. A
  /// book still opens without it, with plainer pages.
  Future<bool> ready() => _ready ??= _install();

  Future<bool> _install() async {
    try {
      final texts = {
        for (final asset in [
          tools,
          PageFiles.styles,
          PageFiles.flowingStyles,
          PageFiles.printedPage,
          PageFiles.screenSpan,
          PageFiles.media,
          PageFiles.drawings,
          PageFiles.aids,
          PageFiles.tapZones,
          PageFiles.pencil,
        ])
          asset: await assets.loadString(asset, cache: false),
      };
      // Written afresh each time the app starts, so an update brings its own.
      final file = File('${(await directory()).path}/reader-tools.js');
      await file.writeAsString(
        PageFiles.iosScript(texts[tools]!, (asset) => texts[asset]!),
        flush: true,
      );
      return await channel.invokeMethod<bool>('tools', {'path': file.path}) ??
          false;
    } catch (_) {
      return false;
    }
  }
}
