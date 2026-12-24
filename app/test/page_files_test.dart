import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monterrey/reader/ios_page_script.dart';
import 'package:monterrey/reader/page_files.dart';

/// What the app adds to a book's pages. The scripts themselves are tested in
/// web/src/reader/appPrintedPage.test.ts and appPageWidth.test.ts.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('test/fonts');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('page_files'));
  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    dir.deleteSync(recursive: true);
  });

  test('a fixed-layout book is left as made', () {
    expect(PageFiles.css(fixed: true), [PageFiles.styles]);
    expect(PageFiles.androidScripts(fixed: true, printed: true), [
      PageFiles.androidVerticalTaps,
      PageFiles.media,
    ]);
    expect(PageFiles.css(fixed: false), contains(PageFiles.flowingStyles));
    expect(
      PageFiles.androidScripts(fixed: false, printed: false),
      isNot(contains(PageFiles.printedPage)),
    );
  });

  test('every file is in the app', () async {
    for (final path in {
      ...PageFiles.css(fixed: false),
      ...PageFiles.androidScripts(fixed: false, printed: true),
    }) {
      expect(await rootBundle.loadString(path), isNotEmpty, reason: path);
    }
  });

  test('on iOS the plugin’s script is replaced by one with ours', () async {
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return true;
    });
    final script = IosPageScript(channel: channel, directory: () async => dir);
    expect(await script.ready(), isTrue);
    expect(await script.ready(), isTrue);
    expect(calls, hasLength(1)); // once, however many books are opened
    expect(calls.single.method, 'tools');

    final text = File((calls.single.arguments as Map)['path'] as String)
        .readAsStringSync();
    // The plugin's own, whole and first, then ours.
    final tools = await rootBundle.loadString(IosPageScript.tools);
    expect(tools, contains('getPageInformation'));
    expect(text, startsWith(tools));
    expect(text, contains('max-width: none !important'));
    expect(text, contains('orphans: 2'));
    expect(text, contains('__cafePrintedPage'));
    expect(
      text.indexOf('__cafeScreenSpan'),
      greaterThan(text.indexOf('__cafePrintedPage')),
    );
    expect(text, isNot(contains('__cafePageWidth')));
    expect(text, contains('__cafeTapZones'));
    // A tap on a drawing is taken before a tap at a side.
    expect(
      text.indexOf('__cafeDrawing'),
      lessThan(text.indexOf('__cafeTapZones')),
    );
    // A fixed-layout page stops before the script for printed pages.
    expect(
      text.indexOf('if (fixed) return;'),
      lessThan(text.indexOf('__cafePrintedPage')),
    );
  });

  test('a book still opens when the script can’t be put in place', () async {
    final script = IosPageScript(channel: channel, directory: () async => dir);
    expect(await script.ready(), isFalse); // no platform side answers
    final broken = IosPageScript(
      channel: channel,
      directory: () => throw const FileSystemException('no room'),
    );
    expect(await broken.ready(), isFalse);
  });
}
