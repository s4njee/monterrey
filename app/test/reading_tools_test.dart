import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:monterrey/data/models.dart';
import 'package:monterrey/data/reading_marks.dart';
import 'package:monterrey/reader/footnotes.dart';
import 'package:monterrey/reader/go_to_page.dart';
import 'package:monterrey/reader/jump_back.dart';
import 'package:monterrey/reader/print_page_list.dart';
import 'package:monterrey/reader/reading_place.dart';

/// Rules for finding your way in a book (Epic 4), shared with the web and
/// desktop reader (web/src/reader/readingTools.test.ts).
void main() {
  final spec = jsonDecode(
    File('../design/reading-tools.json').readAsStringSync(),
  ) as Json;
  List<Json> cases(String part) =>
      ((spec[part] as Json)['cases'] as List).cast<Json>();

  group('footnotes', () {
    for (final c in cases('footnotes')) {
      test(c['name'], () {
        final note = footnoteIn(
          target: c['target'] as String,
          targetHref: c['targetHref'] as String,
          source: c['source'] as String?,
        );
        expect(note?.text, c['note']);
      });
    }
  });

  group('jump back', () {
    Json at(int page) => {
      'href': 'a.xhtml',
      'locations': {'position': page},
    };
    for (final c in cases('jumpBack')) {
      test(c['name'], () {
        final places = JumpBack(
          limit: (c['limit'] ?? (spec['jumpBack'] as Json)['limit']) as int,
        );
        for (final step in (c['steps'] as List).cast<Json>()) {
          switch (step) {
            case {'left': final int page}:
              places.left(at(page));
            case {'arrived': final int page}:
              places.arrived(at(page));
            case {'target': final int page}:
              expect(locatorPosition(places.target), page);
            default:
              expect(locatorPosition(places.take()), step['back']);
          }
        }
      });
    }
  });

  group('printed pages', () {
    final part = spec['printedPages'] as Json;
    final list = PrintPageList([
      for (final [href as String, title as String] in part['pages'] as List)
        (href, title),
    ], (part['files'] as List).cast());
    test('are as printed', () => expect(list.labels, part['labels']));
    for (final c in (part['onScreen'] as List).cast<Json>()) {
      test(c['name'], () {
        final report = c['report'];
        expect(
          list.onScreen(
            'OEBPS/${c['file']}.xhtml',
            report == null ? null : 'cafe:${jsonEncode(report)}',
          ),
          c['label'],
        );
      });
    }
    for (final c in (part['ofFile'] as List).cast<Json>()) {
      test(
        c['name'],
        () => expect(list.ofFile('OEBPS/${c['file']}.xhtml'), c['label']),
      );
    }
    test('a page that only says how much is shown', () {
      expect(list.onScreen('OEBPS/one.xhtml', 'cafe:{"span":0.2}'), isNull);
      expect(screenSpan('cafe:{"span":0.2}'), 0.2);
      expect(screenSpan('cafe:{"on":[]}'), isNull);
      expect(screenSpan('12'), isNull);
      expect(screenSpan('cafe:oops'), isNull);
    });
  });

  group('go to page', () {
    for (final c in cases('goToPage')) {
      test(c['name'], () {
        final pages = PrintedPages(
          labels: (c['labels'] as List).cast(),
          pages: c['pages'] as int,
        );
        expect(pages.hint, c['hint']);
        for (final MapEntry(:key, :value) in (c['find'] as Json).entries) {
          final found = pages.find(key);
          expect(
            found == null ? null : {'index': ?found.index, 'page': ?found.page},
            value,
            reason: key,
          );
        }
      });
    }
  });

  group('marks on the page', () {
    for (final c in cases('marks')) {
      test(c['name'], () {
        final page = c['page'] as Json;
        final positions = page['positions'] as List?;
        final shown = positions != null
            ? ShownPage.pages(positions.cast())
            : ShownPage.text(
                page['href'] as String,
                (page['start'] as num).toDouble(),
                (page['end'] as num).toDouble(),
              );
        expect(markShown(shown, c['locator'] as Json), c['shown']);
      });
    }
    test('before the page says how much it shows, only where it starts', () {
      const page = ShownPage.text('a.xhtml', 0.25, null);
      Json at(double progression) => {
        'href': 'a.xhtml',
        'locations': {'progression': progression},
      };
      expect(markShown(page, at(0.25)), isTrue);
      expect(markShown(page, at(0.3)), isFalse);
      expect(markShown(null, at(0.25)), isFalse);
    });
  });

  ReadingPlace place(String name) {
    final book = ((spec['footer'] as Json)['books'] as Json)[name] as Json;
    return ReadingPlace(
      Book({
        'format': book['countsPages'] == true ? 'cbz' : 'epub',
        'pageCount': book['pageCount'],
        'wordCount': book['wordCount'],
        'contents': [
          for (final c in (book['chapters'] as List).cast<Json>())
            {
              'title': '',
              'level': c['level'],
              'startPosition': c['start'],
              'pages': c['pages'],
            },
        ],
      }),
      (book['wordsPerMinute'] as num).toDouble(),
    );
  }

  group('the place in the footer', () {
    for (final c in cases('footer')) {
      test(c['name'], () {
        final here = place(c['book'] as String);
        final page = c['page'] as int;
        final choice = FooterChoice.byName(c['choice'] as String?);
        expect(
          here.text(page, (c['progress'] as num).toDouble(), choice),
          c['text'],
        );
        if (c['offered'] case final List<dynamic> offered) {
          expect(here.offered(page).map((o) => o.name), offered);
        }
      });
    }
    test('is tapped through and around', () {
      FooterChoice? choice;
      final seen = [
        for (var i = 0; i < 5; i++) choice = place('prose').next(31, choice),
      ];
      expect(seen.map((c) => c.name), [
        'book',
        'percent',
        'none',
        'pages',
        'chapter',
      ]);
    });
    for (final c in cases('chapterLength')) {
      test(
        'a chapter’s length: ${c['name']}',
        () => expect(
          place(c['book'] as String).chapterLength(c['pages'] as int),
          c['text'],
        ),
      );
    }
  });
}
