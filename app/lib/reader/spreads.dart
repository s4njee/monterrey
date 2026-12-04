// Two pages side by side, like an open book (backlog A1.4). The rules and
// their cases are shared with the web reader: design/spreads.json.
import 'dart:ui' show Size;

/// Where Auto shows two pages: landscape windows at least this many points
/// wide. That's every iPad held sideways and Android tablets in landscape, but
/// not phones or upright tablets.
const spreadMinWidth = 900.0;

/// Comics never pair in a view narrower than this.
const pairedMinWidth = 640.0;

bool spreadWindow(Size window) =>
    window.width > window.height && window.width >= spreadMinWidth;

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
List<List<int>> comicGroups(List<bool> spreads, bool pairs) {
  final groups = <List<int>>[];
  for (var i = 0; i < spreads.length; i++) {
    if (pairs &&
        i > 0 &&
        !spreads[i] &&
        i + 1 < spreads.length &&
        !spreads[i + 1]) {
      groups.add([i, ++i]);
    } else {
      groups.add([i]);
    }
  }
  return groups;
}

/// A group's pages from left to right: right-to-left books put the earlier
/// page on the right.
List<int> displayOrder(List<int> group, bool rtl) =>
    rtl ? group.reversed.toList() : group;
