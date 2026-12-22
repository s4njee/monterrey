// Tap zones other than the usual ones (B5.3). Readium turns the page on a tap
// in the outer 30% of either side, and says nothing about whose tap it was. So
// for "either side turns forward" and "off", a tap at an edge is given to
// Readium again at the place that does what the reader chose: the side that
// turns forward, or the middle.
// The app calls __cafeTapZones(mode, rtl) as pages are shown. Fixed-layout
// pages don't need it: there the app takes the taps itself (SideTaps).
(function () {
  if (window.__cafeTapZones) return;
  var zones = { mode: 'sides', rtl: false };
  // iOS works from pointer events, Android from clicks.
  var kind = window.webkit && window.webkit.messageHandlers ? 'pointerup' : 'click';
  var down = null;
  var ours = false;

  window.__cafeTapZones = function (mode, rtl) {
    zones = { mode: mode, rtl: !!rtl };
  };

  // Where on this page Readium should be told the tap at x was; null leaves it.
  function moved(x) {
    var width = window.innerWidth;
    // Readium's own rule: the outer 30% of each side, at least 80 px.
    var edge = Math.min(Math.max(width * 0.3, 80), width / 2);
    var left = x < edge;
    if (!left && x < width - edge) return null;
    if (zones.mode === 'off') return width / 2;
    if (left === zones.rtl) return null; // it turns forward already
    return zones.rtl ? 1 : width - 1;
  }

  function handled(event) {
    var target = event.target;
    if (target && target.closest && target.closest(
      'a[href], button, input, select, textarea, audio, video, label, summary, [contenteditable]')) return true;
    var selection = window.getSelection();
    if (selection && !selection.isCollapsed) return true;
    // A highlight opens its note, wherever it is.
    return Array.prototype.some.call(document.querySelectorAll('[data-group] *'), function (mark) {
      var box = mark.getBoundingClientRect();
      return event.clientX >= box.left && event.clientX <= box.right &&
        event.clientY >= box.top && event.clientY <= box.bottom;
    });
  }

  window.addEventListener('pointerdown', function (event) {
    down = { x: event.clientX, y: event.clientY, at: Date.now() };
  }, true);

  window.addEventListener(kind, function (event) {
    if (ours || zones.mode === 'sides' || event.defaultPrevented || event.button > 0) return;
    if (kind === 'pointerup') {
      // A swipe or a long press ends in one too.
      if (!down || Date.now() - down.at > 500) return;
      if (Math.abs(event.clientX - down.x) > 10 || Math.abs(event.clientY - down.y) > 10) return;
    }
    if (handled(event)) return;
    var x = moved(event.clientX);
    if (x === null) return;
    event.stopImmediatePropagation();
    var said = {
      bubbles: true, cancelable: true, composed: true, view: window,
      clientX: x, clientY: event.clientY, button: event.button, buttons: event.buttons,
      altKey: event.altKey, ctrlKey: event.ctrlKey, shiftKey: event.shiftKey, metaKey: event.metaKey,
    };
    var again;
    if (kind === 'pointerup') {
      said.pointerId = event.pointerId;
      said.pointerType = event.pointerType;
      said.isPrimary = event.isPrimary;
      again = new PointerEvent('pointerup', said);
    } else {
      again = new MouseEvent('click', said);
    }
    ours = true;
    try {
      if (!event.target.dispatchEvent(again)) event.preventDefault();
    } finally {
      ours = false;
    }
  }, true);
})();
