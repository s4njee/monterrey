// Vertical text (B3.4). Readium for Android always scrolls it, and its tap
// handler ignores taps while scrolling. Here a tap at either edge scrolls the
// text by a screen, in the reading direction, and is marked handled so Readium
// drops it. At the chapter's start or end the tap goes through to Readium; the
// app then sees it and turns to the next or previous chapter (EdgeTaps).
(function () {
  if (window.__monterreyVerticalTaps) return;
  window.__monterreyVerticalTaps = true;
  // Readium's own rule: the outer 30% of each side, at least 80 px.
  function edge(width) {
    return Math.min(Math.max(width * 0.3, 80), width / 2);
  }
  function vertical() {
    var root = document.documentElement;
    var mode = getComputedStyle(root).writingMode || '';
    var scrolls = (root.getAttribute('style') || '').indexOf('readium-scroll-on') >= 0;
    return mode.indexOf('vertical') === 0 && scrolls ? mode : null;
  }
  // Scrolls on or back by a screen; false at the chapter's end or start, where
  // Readium and the app turn to the next chapter.
  function turn(forward) {
    var mode = vertical();
    if (!mode) return false;
    var page = document.scrollingElement || document.documentElement;
    var width = page.clientWidth;
    // Chrome counts scrollLeft from the start of the line flow: 0 at the
    // right for vertical-rl, going negative.
    var most = page.scrollWidth - width;
    var at = Math.abs(page.scrollLeft);
    var room = forward ? most - at : at;
    if (room < 2) return false;
    var line = parseFloat(getComputedStyle(document.body).lineHeight) || 0;
    var step = Math.min(room, Math.max(width - line, width / 2));
    var sign = (forward === (mode === 'vertical-rl')) ? -1 : 1;
    page.scrollBy({ left: sign * step, behavior: 'instant' });
    return true;
  }
  // For the keyboard, a remote, the volume buttons and a mouse wheel (B5.1).
  window.__cafeVerticalTurn = turn;
  window.addEventListener('click', function (event) {
    var mode = vertical();
    if (!mode) return;
    if (!window.getSelection().isCollapsed) return;
    if (event.target && event.target.closest && event.target.closest('a, img, svg, button, input, select, textarea, audio, video')) return;
    var width = (document.scrollingElement || document.documentElement).clientWidth;
    var x = event.clientX;
    var zone = edge(width);
    var rtl = mode === 'vertical-rl';
    var forward;
    if (x < zone) forward = rtl;
    else if (x >= width - zone) forward = !rtl;
    else return;
    if (turn(forward)) event.preventDefault();
  }, true);
})();
