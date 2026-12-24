// The reading aids in a book's own page (B3.11, B3.12): the ruler, which dims
// all but a few lines; scrolling by itself; and taps at the sides held for the
// app, which turns the page with a slide or a fade where Readium turns it at
// once. The app talks to it through __cafeAid (lib/reader/reading_aids.dart).
// The web reader has the ruler in web/src/reader/ruler.ts; the rules are
// tested together in ruler.test.ts there.
(function () {
  if (window.__cafeAid) return;
  // iOS works from pointer events, Android from clicks.
  var ios = !!(window.webkit && window.webkit.messageHandlers);
  var kind = ios ? 'pointerup' : 'click';
  var ROOM = 3; // pixels between the band and its lines
  var HELD = 300; // ms the app has to take a tap before Readium gets it
  var PICTURES = 'img, svg, video, canvas, math';
  var TAKEN = 'a[href], button, input, select, textarea, audio, label, summary, [contenteditable], ' + PICTURES;
  var look = { ruler: 0, paper: '#fff', scrolled: false, rtl: false, zones: 'sides', held: false };

  // --- lines ------------------------------------------------------------------

  // The lines the boxes of a page's text make, in reading order.
  function linesOf(boxes, width, rtl) {
    if (!boxes.length) return [];
    var middle = width / 2;
    // With two columns, nothing runs across the middle.
    var two = !boxes.some(function (box) { return box.left < middle - 2 && box.right > middle + 2; });
    function columnOf(box) {
      return !two ? 0 : ((box.left + box.right) / 2 < middle) === !!rtl ? 1 : 0;
    }
    var heights = boxes.map(function (box) { return box.bottom - box.top; }).sort(function (a, b) { return a - b; });
    var tall = heights[heights.length >> 1] * 1.8;
    var lines = [];
    function put(box, big) {
      var column = columnOf(box);
      var height = box.bottom - box.top;
      var line = lines.filter(function (l) {
        var shared = Math.min(l.bottom, box.bottom) - Math.max(l.top, box.top);
        return l.column === column && shared > (big ? 0 : Math.min(l.bottom - l.top, height) / 2);
      })[0];
      if (!line) {
        lines.push({ left: box.left, right: box.right, top: box.top, bottom: box.bottom, column: column });
      } else if (!big) { // a large first letter reaches down past its line
        line.left = Math.min(line.left, box.left);
        line.right = Math.max(line.right, box.right);
        line.top = Math.min(line.top, box.top);
        line.bottom = Math.max(line.bottom, box.bottom);
      }
    }
    function big(box) { return box.bottom - box.top > tall; }
    boxes.filter(function (box) { return !big(box); }).sort(function (a, b) { return a.top - b.top; })
      .forEach(function (box) { put(box, false); });
    boxes.filter(big).forEach(function (box) { put(box, true); });
    return lines.sort(function (a, b) { return a.column - b.column || a.top - b.top; });
  }

  // Whether two neighbours can share a band: a picture has one to itself.
  function together(a, b) {
    var one = a.bottom - a.top;
    var other = b.bottom - b.top;
    return a.column === b.column && Math.max(one, other) <= 4 * Math.min(one, other);
  }

  // The last line of a band of `count` that starts at `start`.
  function bandEnd(lines, start, count) {
    var end = start;
    while (end + 1 < lines.length && end + 1 < start + count && together(lines[end], lines[end + 1])) end++;
    return end;
  }

  // Where the band starts after a step, or undefined past the page's lines.
  function bandStep(lines, start, count, forward) {
    if (forward) {
      var after = bandEnd(lines, start, count) + 1;
      return after < lines.length ? after : undefined;
    }
    if (start <= 0) return undefined;
    var next = start - 1;
    while (next > 0 && next > start - count && together(lines[next - 1], lines[next])) next--;
    return next;
  }

  window.__cafeRulerRules = { linesOf: linesOf, bandEnd: bandEnd, bandStep: bandStep };

  // The boxes of the text and pictures that are whole on the screen.
  function boxesOn() {
    var width = window.innerWidth;
    var height = window.innerHeight;
    var boxes = [];
    var range = document.createRange();
    function add(box) {
      var whole = box.bottom - box.top > height / 2 ? box.bottom > 0 && box.top < height
        : box.top >= -1 && box.bottom <= height + 1;
      if (box.width > 1 && box.height > 1 && whole && box.right > 1 && box.left < width - 1) boxes.push(box);
    }
    function walk(element) {
      Array.prototype.forEach.call(element.childNodes, function (node) {
        if (node.nodeType === 3) {
          if (!node.nodeValue.trim()) return;
          range.selectNodeContents(node);
          Array.prototype.forEach.call(range.getClientRects(), add);
        } else if (node.nodeType === 1) {
          var box = node.getBoundingClientRect();
          if (node.matches(PICTURES)) add(box);
          // Empty for what only its contents take room for.
          else if (!box.width || !box.height ||
            (box.right > 0 && box.left < width && box.bottom > 0 && box.top < height)) walk(node);
        }
      });
    }
    if (document.body) walk(document.body);
    return boxes;
  }

  // --- the ruler ----------------------------------------------------------------

  var band = null;
  var lines = [];
  var start = 0;
  var at = 0;
  var arrive = 'first';
  var settle = 0;
  var sizes = null;

  function read() {
    var vertical = document.body && getComputedStyle(document.body).writingMode.indexOf('vertical') === 0;
    lines = vertical ? [] : linesOf(boxesOn(), window.innerWidth, look.rtl);
  }

  // The line nearest to where the band is.
  function near() {
    var box = band && band.getBoundingClientRect();
    if (!box || !box.height) return Math.min(start, Math.max(0, lines.length - 1));
    var best = 0;
    var least = Infinity;
    lines.forEach(function (line, i) {
      var off = Math.abs(line.top - ROOM - box.top) + (line.left >= box.right || line.right <= box.left ? 1e6 : 0);
      if (off < least) { best = i; least = off; }
    });
    return best;
  }

  function show(index) {
    start = index;
    var first = lines[index];
    if (!band) {
      band = document.createElementNS('http://www.w3.org/1999/xhtml', 'div');
      band.setAttribute('aria-hidden', 'true');
      band.setAttribute('data-reading-ruler', '');
      document.documentElement.appendChild(band);
    }
    if (!first) { band.style.display = 'none'; return; }
    var shown = lines.slice(index, bandEnd(lines, index, look.ruler) + 1);
    var column = lines.filter(function (line) { return line.column === first.column; });
    function least(of, side) { return Math.min.apply(null, of.map(function (line) { return line[side]; })); }
    function most(of, side) { return Math.max.apply(null, of.map(function (line) { return line[side]; })); }
    var left = least(column, 'left') - 6;
    var top = least(shown, 'top') - ROOM;
    band.style.cssText = 'position:fixed;display:block;margin:0;padding:0;border:0;pointer-events:none;' +
      'z-index:2147483647;border-radius:4px;opacity:.8;background:none;left:' + left + 'px;top:' + top + 'px;width:' +
      (most(column, 'right') + 6 - left) + 'px;height:' + (most(shown, 'bottom') + ROOM - top) + 'px;' +
      'box-shadow:0 0 0 300vmax ' + look.paper;
  }

  function place(where) {
    at = window.scrollX;
    read();
    if (where === 'near') show(near());
    else if (where === 'first' || !lines.length) show(0);
    else show(bandStep(lines, lines.length, look.ruler, false) || 0);
  }

  function again() {
    clearTimeout(settle);
    settle = setTimeout(function () { if (look.ruler) place('near'); }, 120);
  }

  function moved() {
    if (!look.ruler) return;
    // While text scrolls, the band stays where it is on the screen and then
    // settles on a line.
    if (look.scrolled) { again(); return; }
    if (Math.abs(window.scrollX - at) < window.innerWidth / 4) return;
    place(arrive);
    arrive = 'first';
  }

  function step(forward) {
    if (!look.ruler) return 'edge';
    read();
    var next = lines.length ? bandStep(lines, near(), look.ruler, forward) : undefined;
    arrive = next === undefined && !forward ? 'last' : 'first';
    if (next === undefined) return 'edge';
    show(next);
    return 'moved';
  }

  window.addEventListener('scroll', moved, true);
  window.addEventListener('resize', again);

  // --- scrolling by itself --------------------------------------------------------

  var pace = 0; // pixels a second
  var asked = 0;
  var frame = 0;
  var last = 0;
  var spot = 0;
  var ended = 0;

  function roll(time) {
    // The app asks the page on the screen every half second. One it no longer
    // asks, since another chapter took its place, stops.
    if (!pace || Date.now() - asked > 1500) { frame = 0; pace = 0; return; }
    frame = requestAnimationFrame(roll);
    var passed = Math.min(100, time - last);
    last = time;
    var root = document.scrollingElement || document.documentElement;
    if (Math.abs(root.scrollTop - spot) > 2) spot = root.scrollTop; // the reader's finger
    if (root.scrollTop + window.innerHeight >= root.scrollHeight - 2) {
      ended = ended || Date.now();
      return;
    }
    ended = 0;
    spot += pace * passed / 1000;
    root.scrollTop = spot;
  }

  function scroll(speed) {
    pace = speed;
    asked = Date.now();
    if (!speed) return 'off';
    if (!frame) {
      ended = 0;
      spot = (document.scrollingElement || document.documentElement).scrollTop;
      frame = requestAnimationFrame(function (time) { last = time; frame = requestAnimationFrame(roll); });
    }
    // A moment to read the last lines.
    return ended && Date.now() - ended > 1500 ? 'end' : 'on';
  }

  // --- taps -----------------------------------------------------------------------

  var down = null;
  var fingers = 0;
  var ours = false;
  var said = '';
  var held = null;

  // Gives Readium the tap, where [x] is.
  function release(event, x, y) {
    var again = {
      bubbles: true, cancelable: true, composed: true, view: window, clientX: x, clientY: y,
      button: event.button, buttons: event.buttons,
    };
    var copy;
    if (ios) {
      again.pointerId = event.pointerId;
      again.pointerType = event.pointerType;
      again.isPrimary = event.isPrimary;
      copy = new PointerEvent('pointerup', again);
    } else {
      copy = new MouseEvent('click', again);
    }
    ours = true;
    try {
      (document.body || document.documentElement).dispatchEvent(copy);
    } finally {
      ours = false;
    }
  }

  // Readium on iOS has seen the finger come down, so it hears it lift: in the
  // middle, where it turns nothing. The app puts its controls back.
  function lift(event) {
    if (ios) release(event, window.innerWidth / 2, window.innerHeight / 2);
  }

  function takeHeld() {
    if (!held) return;
    clearTimeout(held.timer);
    lift(held.event);
    held = null;
  }

  // What the last tap was for, once: '' before one is known, 'ruler', 'forward'
  // or 'back' for the app to turn, or 'none' when it was Readium's.
  function tapped() {
    var now = said;
    said = '';
    if (now === 'forward' || now === 'back') takeHeld();
    return now;
  }

  // Readium's own rule: the outer 30% of each side, at least 80 px.
  function sideOf(x) {
    var width = window.innerWidth;
    var edge = Math.min(Math.max(width * 0.3, 80), width / 2);
    if (look.scrolled) return null;
    return x < edge ? 'left' : x >= width - edge ? 'right' : null;
  }

  function busy(event) {
    var target = event.target;
    if (target && target.closest && target.closest(TAKEN)) return true;
    var selection = window.getSelection();
    if (selection && !selection.isCollapsed) return true;
    // A highlight opens its note, wherever it is.
    return Array.prototype.some.call(document.querySelectorAll('[data-group] *'), function (mark) {
      var box = mark.getBoundingClientRect();
      return event.clientX >= box.left && event.clientX <= box.right &&
        event.clientY >= box.top && event.clientY <= box.bottom;
    });
  }

  // Brings the band to a tapped line; false when it's there already.
  function rulerTo(x, y) {
    var box = band && band.getBoundingClientRect();
    if (box && x >= box.left && x <= box.right && y >= box.top && y <= box.bottom) return false;
    read();
    var two = lines.some(function (line) { return line.column === 1; });
    var column = two && (x < window.innerWidth / 2) === look.rtl ? 1 : 0;
    var best = -1;
    var least = Infinity;
    lines.forEach(function (line, i) {
      var off = Math.max(line.top - y, y - line.bottom, 0);
      if (line.column === column && off < least) { best = i; least = off; }
    });
    // Beside a short line the band has already is on the band too.
    var now = near();
    if (best < 0 || (best >= now && best <= bandEnd(lines, now, look.ruler))) return false;
    show(best);
    return true;
  }

  window.addEventListener('pointerdown', function (event) {
    fingers = event.isPrimary === false ? fingers + 1 : 1;
    down = { x: event.clientX, y: event.clientY, at: Date.now() };
    said = '';
  }, true);

  window.addEventListener(kind, function (event) {
    if (ours || (!look.ruler && !look.held) || event.defaultPrevented || event.button > 0) return;
    if (ios && (!down || fingers > 1 || Date.now() - down.at > 500 ||
      Math.abs(event.clientX - down.x) > 10 || Math.abs(event.clientY - down.y) > 10)) return;
    said = 'none';
    if (busy(event)) return;
    var side = sideOf(event.clientX);
    if (side && look.zones !== 'off') {
      if (!look.held) return;
      var forward = look.zones === 'forward' || (side === 'left') === look.rtl;
      event.preventDefault();
      event.stopImmediatePropagation();
      if (held) takeHeld();
      said = forward ? 'forward' : 'back';
      held = {
        event: event,
        timer: setTimeout(function () {
          held = null;
          said = '';
          release(event, forward === look.rtl ? 1 : window.innerWidth - 1, event.clientY);
        }, HELD),
      };
    } else if (look.ruler && rulerTo(event.clientX, event.clientY)) {
      event.preventDefault();
      event.stopImmediatePropagation();
      said = 'ruler';
      lift(event);
    }
  }, true);

  // Whether a field of the book's own has the keyboard, as in a quiz: the
  // reader's keys are letters there (B5.1).
  function typing() {
    var at = document.activeElement;
    return !!(at && at.matches && at.matches('input, textarea, select, [contenteditable]:not([contenteditable="false"])'));
  }

  // --- the app --------------------------------------------------------------------

  window.__cafeAid = function (ask) {
    if (ask.look) {
      var same = JSON.stringify(ask.look) === JSON.stringify(look);
      var had = look.ruler;
      look = ask.look;
      if (same) return '';
      if (look.ruler) {
        if (!sizes && window.ResizeObserver && document.body) {
          // The page flows again as its fonts and settings arrive.
          sizes = new ResizeObserver(again);
          sizes.observe(document.body);
        }
        place(had ? 'near' : 'first');
      } else if (band) {
        band.remove();
        band = null;
      }
      return '';
    }
    if ('step' in ask) return step(ask.step);
    if ('scroll' in ask) return scroll(ask.scroll);
    if (ask.tap) return tapped();
    if (ask.typing) return typing() ? 'yes' : 'no';
    return '';
  };
})();
