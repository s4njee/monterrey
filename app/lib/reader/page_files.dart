import 'dart:convert';

/// The styles and scripts the app adds to a book's pages (assets/reader).
///
/// Readium's plugin adds them on Android from a list. On iOS (0.10.1) it takes
/// the list but never uses it: all it adds is its own script, the same for
/// every book opened until the app closes. So there the app puts [iosScript]
/// in that script's place (see ios_page_script.dart).
abstract final class PageFiles {
  static const _folder = 'assets/reader';

  /// For every book.
  static const styles = '$_folder/paper.css';

  /// Whole tables, code, headings kept with their text, figures (B3.3). A
  /// fixed-layout page is shown as made.
  static const flowingStyles = '$_folder/pages.css';

  /// Which printed page is on the screen (B4.3).
  static const printedPage = '$_folder/printed-page.js';

  /// How much of its file the screen shows (B4.2). After [printedPage].
  static const screenSpan = '$_folder/screen-span.js';

  /// What a tap at either side does, when it isn't the usual (B5.3). In a
  /// fixed-layout book the app takes those taps itself (SideTaps).
  static const tapZones = '$_folder/tap-zones.js';

  /// Players in the book's pages (B15.6).
  static const media = '$_folder/media.js';

  /// A tap on a drawing (SVG), held for the app to show it full screen (B3.3).
  static const drawings = '$_folder/drawings.js';

  /// The ruler, scrolling by itself, and taps held for a slide or a fade
  /// (B3.11, B3.12). Before [tapZones], whose taps it may take.
  static const aids = '$_folder/aids.js';

  /// The words a pencil is dragged over (B7.5).
  static const pencil = '$_folder/pencil.js';

  /// Android only. Edge taps scroll vertical text, which Readium there always
  /// scrolls (B3.4); the script does nothing in other books.
  static const androidVerticalTaps = '$_folder/vertical-taps.js';

  /// Android only. Pages keep to the window's width while it changes in steps.
  static const androidPageWidth = '$_folder/page-width.js';

  static List<String> css({required bool fixed}) => [
    styles,
    if (!fixed) flowingStyles,
  ];

  static List<String> androidScripts({
    required bool fixed,
    required bool printed,
  }) => [
    if (!fixed) drawings, // first: it keeps its taps from the others
    if (!fixed) aids,
    if (!fixed) tapZones, // next: it may move the tap the next one sees
    androidVerticalTaps,
    media,
    if (!fixed) androidPageWidth,
    if (!fixed && printed) printedPage,
    if (!fixed) screenSpan,
    if (!fixed) pencil,
  ];

  /// The plugin's own script, [tools], followed by the app's files, given
  /// their text by [read]. It runs in every page of every book as the page
  /// starts to load, after Readium's script has said whether the page is a
  /// fixed one.
  static String iosScript(String tools, String Function(String asset) read) {
    final all = jsonEncode(read(styles));
    final flowing = jsonEncode(read(flowingStyles));
    return '''
$tools
;(function () {
  if (window.__cafePageFiles) return;
  window.__cafePageFiles = true;
  var fixed = !!(window.readium && window.readium.isFixedLayout);
  function style(css) {
    var element = document.createElement('style');
    element.textContent = css;
    (document.head || document.documentElement).appendChild(element);
  }
  // After the book's styles and Readium's, as on Android.
  function styles() {
    style($all);
    if (!fixed) style($flowing);
  }
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', styles);
  else styles();
${read(media)}
  if (fixed) return;
${read(drawings)}
${read(aids)}
${read(tapZones)}
${read(printedPage)}
${read(screenSpan)}
${read(pencil)}
})();
''';
  }
}
