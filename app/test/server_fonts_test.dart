import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monterrey/data/reading_settings.dart';
import 'package:monterrey/data/server_fonts.dart';
import 'package:monterrey/pages/reading_settings_sheet.dart';
import 'package:monterrey/theme/paper_theme.dart';

/// Fonts an admin uploaded for everyone (B3.9).
void main() {
  const id = '0123456789abcdef';
  const font = ServerFont(id: id, family: 'Brand Serif', format: 'ttf');
  late Directory dir;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('monterrey-fonts');
  });
  tearDown(() async {
    ServerFonts.instance.replaceForTest(dir, const []);
    await dir.delete(recursive: true);
  });

  test('are chosen as server:<id>, and set aside by a bundled font', () {
    final s = ReadingSettings.fromJson({'font': 'server:$id'}, version: 2);
    expect(s.serverFont, id);
    expect(s.toJson(), {'font': 'server:$id'});
    // Until it's kept here, the book reads in the default font.
    expect(s.family, 'Literata');
    ServerFonts.instance.replaceForTest(dir, [font]);
    expect(s.family, 'cafe-font-$id');
    final bundled = s.copyWith(font: ReadingFont.atkinson);
    expect(bundled.serverFont, isNull);
    expect(bundled.toJson(), {'font': 'atkinson'});
    expect(bundled.withServerFont(id).toJson(), {'font': 'server:$id'});
    // Other changes keep it.
    expect(s.copyWith(lineHeight: 1.8).serverFont, id);
    for (final bad in ['server:../x', 'server:0123', 'comic-sans']) {
      expect(
        ReadingSettings.fromJson({'font': bad}, version: 2).toJson(),
        isEmpty,
      );
    }
  });

  test('reach the book only where the platform can serve them', () {
    final s = ReadingSettings.fromJson({'font': 'server:$id'}, version: 2);
    expect(font.assetPath, 'cafe-fonts/$id.ttf');
    ServerFonts.instance.replaceForTest(dir, [font], servable: false);
    // Listed, but the book reads in the default font.
    expect(ServerFonts.instance.byId(id), font);
    expect(ServerFonts.instance.servable, isEmpty);
    expect(s.family, 'Literata');
  });

  testWidgets('show after the bundled fonts and can be chosen', (tester) async {
    String? chosen;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildPaperTheme(PaperTheme.day),
        home: Scaffold(
          body: SingleChildScrollView(
            child: ReadingFontList(
              font: ReadingFont.literata,
              onChanged: (_) {},
              serverFonts: const [font],
              onServerFont: (id) => chosen = id,
            ),
          ),
        ),
      ),
    );
    expect(find.text('Brand Serif'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('font-server-$id')));
    expect(chosen, id);
  });
}
