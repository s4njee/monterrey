// Tells the app where the print edition's pages start on the screen (B4.3).
// The app has the book's page list, but this file is fixed and can't be given
// it. So it reports the ids that start on the screen, in reading order, and
// the nearest ones before it; the app finds the pages among them
// (lib/reader/print_page_list.dart). Readium asks for getPageInformation() at
// every new position and passes physicalPage on, so the report goes there.
(function () {
  if (window.__cafePrintedPage) return;
  window.__cafePrintedPage = true;
  var LIMIT = 1000; // ids before the screen; books with an id on every word have more
  var EDGE = 2;

  function rtl() {
    var root = getComputedStyle(document.documentElement);
    var body = getComputedStyle(document.body);
    return root.direction === 'rtl' || body.direction === 'rtl' || body.writingMode === 'vertical-rl';
  }

  // Where a box starts: -1 before the screen, 0 on it, 1 after it.
  function side(box, right) {
    if (box.top >= window.innerHeight - EDGE) return 1;
    if (box.top < -EDGE) return -1;
    if (right) return box.right > window.innerWidth + EDGE ? -1 : box.right <= EDGE ? 1 : 0;
    return box.left < -EDGE ? -1 : box.left >= window.innerWidth - EDGE ? 1 : 0;
  }

  function texts(from) {
    var walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
    walker.currentNode = from;
    return function () {
      for (var node = walker.nextNode(); node; node = walker.nextNode()) {
        if (!node.data.trim()) continue;
        var range = document.createRange();
        range.selectNodeContents(node);
        var boxes = range.getClientRects();
        if (boxes.length) return { node: node, boxes: boxes };
      }
      return null;
    };
  }

  function shown(boxes, right) {
    return Array.prototype.some.call(boxes, function (box) { return side(box, right) === 0; });
  }

  function heading(node) {
    return !!node.parentElement.closest('h1, h2, h3, h4, h5, h6, header');
  }

  var MEDIA = 'img, svg, video, audio, canvas, object, iframe, math, hr';

  // The box of the first text or picture from an element on.
  function content(element) {
    var walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT | NodeFilter.SHOW_ELEMENT);
    walker.currentNode = element;
    for (var node = walker.nextNode(), i = 0; node && i < 500; node = walker.nextNode(), i++) {
      var boxes = [];
      if (node.nodeType === Node.TEXT_NODE) {
        if (!node.data.trim()) continue;
        var range = document.createRange();
        range.selectNodeContents(node);
        boxes = range.getClientRects();
      } else if (node.matches(MEDIA)) {
        boxes = node.getClientRects();
      }
      if (boxes.length) return boxes[0];
    }
    return null;
  }

  function empty(element) {
    return !element.textContent.trim() && !element.matches(MEDIA) && !element.querySelector(MEDIA);
  }

  // Where an element starts. A page's marker is often empty or hidden, and an
  // empty one can end a screen when its page's text starts the next: there it's
  // where the text after it starts.
  function start(element) {
    var boxes = element.getClientRects();
    return (!boxes.length || empty(element)) && content(element) || boxes[0];
  }

  // Readium goes to an id by its element's bounding box, so Go to page stopped
  // a screen early at such a marker, or at the chapter's start for a hidden one.
  function place(marked) {
    for (var i = 0; i < marked.length; i++) {
      if (marked[i].getClientRects().length && !empty(marked[i])) continue;
      marked[i].getBoundingClientRect = function () {
        return start(this) || Element.prototype.getBoundingClientRect.call(this);
      };
    }
  }

  function ids() {
    return document.querySelectorAll('body[id], body [id], body a[name]');
  }

  function report() {
    var right = rtl();
    var marked = ids();
    var before = [], on = [], last = null;
    for (var i = 0; i < marked.length; i++) {
      var box = start(marked[i]);
      if (!box) continue;
      var at = side(box, right);
      if (at < 0) before.push(last = marked[i]);
      else if (at === 0) on.push(marked[i]);
    }
    // How many of them come before any text on the screen: a page that starts
    // there shares the screen with no earlier one. A heading just before the
    // page's number belongs to that page: no page ends with one.
    var clear = on.length;
    if (on.length) {
      var next = texts(last || document.body), text = next();
      while (text && !(shown(text.boxes, right) && !heading(text.node))) text = next();
      if (text) {
        clear = on.filter(function (e) {
          return e.compareDocumentPosition(text.node) & Node.DOCUMENT_POSITION_FOLLOWING;
        }).length;
      }
    }
    var name = function (e) { return e.id || e.getAttribute('name'); };
    return 'cafe:' + JSON.stringify({
      on: on.map(name),
      clear: clear,
      before: before.slice(-LIMIT).reverse().map(name),
      more: before.length > LIMIT,
    });
  }

  function wrap(tools) {
    var information = tools.getPageInformation;
    tools.getPageInformation = function () {
      var result = information.apply(this, arguments);
      try {
        result.physicalPage = report();
      } catch (_) {
        result.physicalPage = null;
      }
      return result;
    };
    return tools;
  }

  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', function () { place(ids()); });
  else place(ids());

  // Readium's tools arrive after the page has loaded.
  var tools = window.flutterReadium && wrap(window.flutterReadium);
  if (tools) return;
  Object.defineProperty(window, 'flutterReadium', {
    configurable: true,
    get: function () { return tools; },
    set: function (value) { tools = value && wrap(value); },
  });
})();
