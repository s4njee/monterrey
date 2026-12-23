// Tells the app how much of its file the screen shows (B4.2), so a bookmark or
// a page note anywhere on the screen shows its sign in the corner, not only one
// at the top. Readium says where the screen starts (progression). It asks for
// getPageInformation() at every new position and passes physicalPage on, so the
// answer goes there, with the printed pages' when printed-page.js, which runs
// first, has put them there.
(function () {
  if (window.__cafeScreenSpan) return;
  window.__cafeScreenSpan = true;
  var EDGE = 2;

  function span() {
    var root = document.scrollingElement || document.documentElement;
    if (root.scrollWidth > window.innerWidth + EDGE) return window.innerWidth / root.scrollWidth;
    return Math.min(1, window.innerHeight / Math.max(root.scrollHeight, 1));
  }

  function wrap(tools) {
    var information = tools.getPageInformation;
    tools.getPageInformation = function () {
      var result = information.apply(this, arguments);
      try {
        var page = String(result.physicalPage || '');
        var report = page.indexOf('cafe:') === 0 ? JSON.parse(page.slice(5)) : {};
        report.span = span();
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
