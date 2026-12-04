import 'dart:convert';
import 'dart:io';
import 'dart:ui' show Size;

import 'package:flutter_test/flutter_test.dart';
import 'package:monterrey/reader/spreads.dart';

/// The cases are shared with the web reader (web/src/reader/spreads.test.ts).
void main() {
  final spec = jsonDecode(
    File('../design/spreads.json').readAsStringSync(),
  ) as Map<String, dynamic>;
  List<Map<String, dynamic>> cases(String name) =>
      (spec[name] as List).cast<Map<String, dynamic>>();
  List<int> ints(Object? list) => (list as List).cast<int>();

  group('the shared window rule', () {
    test('uses the spec’s widths', () {
      final window = spec['window'] as Map<String, dynamic>;
      expect(spreadMinWidth, window['minWidth']);
      expect(pairedMinWidth, window['minPairedWidth']);
    });
    for (final c in cases('spreadWindow')) {
      test(c['name'], () {
        final size = Size(
          (c['width'] as num).toDouble(),
          (c['height'] as num).toDouble(),
        );
        expect(spreadWindow(size), c['spread']);
      });
    }
  });

  group('epubColumns', () {
    for (final c in cases('epubColumns')) {
      test(c['name'], () {
        final choice = PageChoice.values.byName(c['choice'] as String);
        expect(
          epubColumns(choice, c['spreadWindow'] as bool, c['scroll'] as bool),
          c['columns'],
        );
      });
    }
  });

  group('comicPairs', () {
    for (final c in cases('comicPairs')) {
      test(c['name'], () {
        final layout = ComicLayout.values.byName(c['layout'] as String);
        expect(
          comicPairs(
            layout,
            c['spreadWindow'] as bool,
            (c['width'] as num).toDouble(),
          ),
          c['pairs'],
        );
      });
    }
  });

  group('comicGroups', () {
    for (final c in cases('comicGroups')) {
      test(c['name'], () {
        final spreads = (c['spreads'] as List).cast<bool>();
        expect(comicGroups(spreads, c['pairs'] as bool), [
          for (final group in c['groups'] as List) ints(group),
        ]);
      });
    }
  });

  group('displayOrder', () {
    for (final c in cases('displayOrder')) {
      test(c['name'], () {
        expect(displayOrder(ints(c['group']), c['rtl'] as bool), c['order']);
      });
    }
  });

  test('a comic layout saved before Auto keeps its meaning', () {
    expect(ComicLayout.saved(null, null), ComicLayout.auto);
    expect(ComicLayout.saved(null, 'spread'), ComicLayout.auto);
    expect(ComicLayout.saved(null, 'single'), ComicLayout.single);
    expect(ComicLayout.saved(null, 'webtoon'), ComicLayout.scroll);
    expect(ComicLayout.saved('spread', 'single'), ComicLayout.spread);
  });
}
