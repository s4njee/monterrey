// Tells the app how much of its file the screen shows (B4.2), so a bookmark or
// a page note anywhere on the screen shows its sign in the corner, not only one
// at the top. Readium says where the screen starts (progression). It asks for
// getPageInformation() at every new position and passes physicalPage on, so the
// answer goes there, with the printed pages' when printed-page.js, which runs
// first, has put them there. The ids that start on the screen go along, for a
// recording that names the words it reads by them (B15.6).
(function () {
  if (window.__cafeScreenSpan) return;
  window.__cafeScreenSpan = true;
  var EDGE = 2;

  function span() {
    var root = document.scrollingElement || document.documentElement;
    if (root.scrollWidth > window.innerWidth + EDGE) return window.innerWidth / root.scrollWidth;
    return Math.min(1, window.innerHeight / Math.max(root.scrollHeight, 1));
  }

  function ids() {
    var found = [];
    var all = document.querySelectorAll('body [id]');
    for (var i = 0; i < all.length && found.length < 300; i++) {
      var box = all[i].getClientRects()[0];
      if (box && box.right > 1 && box.left < window.innerWidth - 1 &&
        box.bottom > 1 && box.top < window.innerHeight - 1) found.push(all[i].id);
    }
    return found;
  }

  function wrap(tools) {
    var information = tools.getPageInformation;
    tools.getPageInformation = function () {
      var result = information.apply(this, arguments);
      try {
        var page = String(result.physicalPage || '');
        var report = page.indexOf('cafe:') === 0 ? JSON.parse(page.slice(5)) : {};
        report.span = span();
        report.ids = ids();
        result.physicalPage = 'cafe:' + JSON.stringify(report);
      } catch (_) { /* the page is reported without it */ }
      return result;
    };
    return tools;
  }

  // Readium's tools arrive after the page has loaded.
  if (window.flutterReadium) {
    wrap(window.flutterReadium);
    return;
  }
  var tools;
  var first = Object.getOwnPropertyDescriptor(window, 'flutterReadium');
  Object.defineProperty(window, 'flutterReadium', {
    configurable: true,
    get: function () { return tools; },
    set: function (value) {
      if (first && first.set) {
        first.set.call(window, value);
        value = first.get.call(window);
      }
      tools = value && wrap(value);
    },
  });
})();
