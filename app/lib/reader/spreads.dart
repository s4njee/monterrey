// Two pages side by side, like an open book (backlog A1.4). The rules and
// their cases are shared with the web reader: design/spreads.json.
import 'dart:ui' show Size;

/// Where Auto shows two pages of a comic or a fixed-layout book: landscape
/// windows at least this many points wide. That's every iPad held sideways and Android tablets in landscape, but
/// not phones or upright tablets.
const spreadMinWidth = 900.0;

/// Where Auto shows two pages of text (B3.10). Text doesn't scale to fit as a
/// comic's pages do: in a narrower window, such as an iPad mini held sideways,
/// its columns are too narrow.
const textSpreadMinWidth = 1150.0;

/// Comics never pair in a view narrower than this.
const pairedMinWidth = 640.0;

bool spreadWindow(Size window) =>
    window.width > window.height && window.width >= spreadMinWidth;

/// As [spreadWindow], for a book whose text flows.
bool textSpreadWindow(Size window) =>
    window.width > window.height && window.width >= textSpreadMinWidth;

/// The EPUB page choice. Stored globally, as on the web.
enum PageChoice {
  auto('Auto'),
  one('One page'),
  two('Two pages');

  const PageChoice(this.label);
  final String label;
}

/// Columns for Readium. Two pages only make sense for page turns.
int epubColumns(PageChoice choice, bool spreadWindow, bool scroll) {
  if (scroll) return 1;
  return switch (choice) {
    PageChoice.one => 1,
    PageChoice.two => 2,
    PageChoice.auto => spreadWindow ? 2 : 1,
  };
}

/// The comic layout, with the web's names and labels.
enum ComicLayout {
  auto('Auto'),
  single('Single page'),
  spread('Two pages'),
  scroll('Vertical scrolling');

  const ComicLayout(this.label);
  final String label;

  /// The saved choice. Before Auto existed the app saved `layout`: "spread"
  /// then meant two pages in landscape, which Auto now does.
  static ComicLayout saved(String? pages, String? layout) =>
      values.asNameMap()[pages] ??
      switch (layout) {
        'single' => single,
        'webtoon' => scroll,
        _ => auto,
      };
}

/// Whether comic pages are shown in pairs, in a view [width] points wide.
bool comicPairs(ComicLayout layout, bool spreadWindow, double width) {
  if (width < pairedMinWidth) return false;
  return layout == ComicLayout.spread ||
      (layout == ComicLayout.auto && spreadWindow);
}

/// The pages shown together, as indexes into [spreads] (whether each page is
/// a double-page spread). In pairs the cover is alone (it's a right-hand page
/// in print), a double-page spread is alone, and pairing starts again after it.
/// A page the reader shifted at (B8.8) is alone too, so later pairs move on.
List<List<int>> comicGroups(
  List<bool> spreads,
  bool pairs, {
  Set<int> shifts = const {},
}) {
  final groups = <List<int>>[];
  for (var i = 0; i < spreads.length; i++) {
    if (pairs &&
        i > 0 &&
        !spreads[i] &&
        i + 1 < spreads.length &&
        !spreads[i + 1] &&
        !shifts.contains(i) &&
        !shifts.contains(i + 1)) {
      groups.add([i, ++i]);
    } else {
      groups.add([i]);
    }
  }
  return groups;
}

/// The first page of the spread before or after the one holding [page], in a
/// fixed-layout book of [count] pages that Readium pairs: the cover alone,
/// then two by two. Null at either end, or when [page] isn't known (B3.4).
int? spreadTurnTarget(int page, int count, {required bool forward}) {
  if (page < 0 || page >= count) return null;
  final groups = comicGroups(List.filled(count, false), true);
  final at = groups.indexWhere((group) => group.contains(page));
  final next = at + (forward ? 1 : -1);
  if (next < 0 || next >= groups.length) return null;
  return groups[next].first;
}

/// A group's pages from left to right: right-to-left books put the earlier
/// page on the right.
List<int> displayOrder(List<int> group, bool rtl) =>
    rtl ? group.reversed.toList() : group;

/// What a wide page does where one page shows at a time (B8.8).
enum WidePages {
  whole('Whole'),
  split('Split in two'),
  rotate('Turn sideways');

  const WidePages(this.label);
  final String label;

  static WidePages saved(String? name) =>
      values.where((value) => value.name == name).firstOrNull ?? whole;
}

enum WidePart { whole, left, right, rotate }

/// The views of a page in reading order: a wide page shown alone is whole,
/// its two halves, or turned a quarter anticlockwise.
List<WidePart> wideParts(bool spread, bool pairs, WidePages wide, bool rtl) {
  if (!spread || pairs || wide == WidePages.whole) {
    return const [WidePart.whole];
  }
  if (wide == WidePages.rotate) return const [WidePart.rotate];
  return rtl
      ? const [WidePart.right, WidePart.left]
      : const [WidePart.left, WidePart.right];
}

/// Shift by one page, pressed on the pages shown from [page]: adds a shift
/// there, or takes it away.
List<int> shiftAt(Iterable<int> shifts, int page) {
  final next = {...shifts};
  if (!next.remove(page)) next.add(page);
  return next.toList()..sort();
}

/// A webtoon (B8.2): most pages of known size are more than three times
/// taller than wide. On Auto it opens in vertical scroll.
bool isWebtoon(Iterable<Size> pages) {
  final known = pages.where((page) => page.width > 0 && page.height > 0);
  final tall = known.where((page) => page.height > 3 * page.width).length;
  return known.isNotEmpty && tall * 2 > known.length;
}

/// How much of the width a vertical strip takes, in percent (B8.2).
const stripWidths = [60, 75, 100];
int stripWidth(int? chosen, bool spreadWindow) =>
    chosen ?? (spreadWindow ? 75 : 100);
