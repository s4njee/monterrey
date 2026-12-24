import 'dart:io';

import 'package:flutter/services.dart';

/// flutter_test renders text with a placeholder font unless real fonts are
/// loaded; load the bundled ones so goldens show actual Literata / DM Sans.
Future<void> loadAppFonts() async {
  Future<void> load(
    String family,
    List<String> files, {
    String dir = 'assets/fonts',
  }) async {
    final loader = FontLoader(family);
    for (final f in files) {
      final bytes = File('$dir/$f').readAsBytesSync();
      loader.addFont(Future.value(ByteData.sublistView(bytes)));
    }
    await loader.load();
  }

  await load('Literata', ['Literata.ttf', 'Literata-Italic.ttf']);
  await load('DM Sans', ['DMSans.ttf', 'DMSans-Italic.ttf']);
  // Reading fonts, each shown in its own name in Reading settings.
  await load('Newsreader', ['Newsreader.ttf']);
  await load('Source Serif 4', ['SourceSerif4.ttf']);
  await load('Atkinson Hyperlegible Next', ['AtkinsonHyperlegibleNext.ttf']);

  // Material icons ship with the Flutter SDK rather than the app.
  final flutterRoot = Platform.environment['FLUTTER_ROOT'];
  if (flutterRoot != null) {
    await load('MaterialIcons', [
      'MaterialIcons-Regular.otf',
    ], dir: '$flutterRoot/bin/cache/artifacts/material_fonts');
  }
}
