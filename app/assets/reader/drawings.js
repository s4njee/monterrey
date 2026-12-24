// Drawings (SVG) full screen, like other pictures (B3.3). Flutter can't draw an
// SVG, and Readium doesn't say when one written into the page is tapped. So a
// tap on one is held here and the page draws it onto a PNG; the app asks for it
// after each tap (lib/reader/page_taps.dart).
// The web reader does the same in web/src/reader/drawings.ts.
(function () {
  if (window.__cafeDrawing) return;
  var XLINK = 'http://www.w3.org/1999/xlink';
  var LONGEST = 2400; // pixels, on the longer side
  var SMALLEST = 64; // ornaments and formulas aren't pictures to open
  var LOOKS = ('color display visibility opacity fill fill-opacity fill-rule stroke stroke-width stroke-opacity ' +
    'stroke-dasharray stroke-dashoffset stroke-linecap stroke-linejoin stroke-miterlimit stop-color stop-opacity ' +
    'font-family font-size font-style font-weight letter-spacing word-spacing text-anchor dominant-baseline ' +
    'paint-order marker-start marker-mid marker-end clip-path mask filter').split(' ');
  // iOS works from pointer events, Android from clicks.
  var ios = !!(window.webkit && window.webkit.messageHandlers);
  var kind = ios ? 'pointerup' : 'click';
  var down = null;
  var fingers = 0;
  var ours = false;
  var said = '';

  // What the last tap was, once: '' before one, 'none' when it wasn't on a
  // drawing, 'wait' while one is made, then the drawing as JSON.
  window.__cafeDrawing = function () {
    var now = said;
    if (now !== 'wait') said = '';
    return now;
  };

  function drawingAt(target) {
    if (!target || !target.closest || target.closest('a[href], a[*|href], button, [data-group]')) return null;
    var image = target.closest('img');
    var found = image && /^data:image\/svg|\.svgz?([?#]|$)/i.test(image.currentSrc || image.src) ? image : null;
    if (!found) {
      found = target.closest('svg');
      while (found && found.ownerSVGElement) found = found.ownerSVGElement;
    }
    if (!found) return null;
    var box = found.getBoundingClientRect();
    return Math.min(box.width, box.height) >= SMALLEST ? found : null;
  }

  function captionOf(drawing) {
    var figure = drawing.closest('figure');
    var words = figure && figure.querySelector('figcaption');
    var title = drawing.querySelector('title');
    return ((words && words.textContent) || drawing.getAttribute('alt') || drawing.getAttribute('aria-label') ||
      (title && title.textContent) || '').replace(/\s+/g, ' ').trim();
  }

  function paperBehind(element) {
    for (var at = element; at; at = at.parentElement) {
      var colour = getComputedStyle(at).backgroundColor;
      if (colour && !/^(transparent|rgba\(.*, 0\))$/.test(colour)) return colour;
    }
    return '#fff';
  }

  function inlined(href) {
    return fetch(href).then(function (answer) { return answer.blob(); }).then(function (blob) {
      return new Promise(function (resolve, reject) {
        var reader = new FileReader();
        reader.onload = function () { resolve(reader.result); };
        reader.onerror = reject;
        reader.readAsDataURL(blob);
      });
    });
  }

  // The drawing on its own, with the look the page's styles give it.
  function standalone(svg, width, height) {
    var copy = svg.cloneNode(true);
    var from = [svg].concat(Array.prototype.slice.call(svg.querySelectorAll('*')));
    var to = [copy].concat(Array.prototype.slice.call(copy.querySelectorAll('*')));
    from.forEach(function (element, i) {
      var style = getComputedStyle(element);
      if (to[i].style) LOOKS.forEach(function (look) { to[i].style.setProperty(look, style.getPropertyValue(look)); });
    });
    var box = svg.getBoundingClientRect();
    if (!copy.hasAttribute('viewBox')) {
      copy.setAttribute('viewBox', '0 0 ' + ((svg.width && svg.width.baseVal.value) || box.width) + ' ' +
        ((svg.height && svg.height.baseVal.value) || box.height));
    }
    copy.setAttribute('width', width);
    copy.setAttribute('height', height);
    copy.setAttribute('xmlns', 'http://www.w3.org/2000/svg');
    // An image can't fetch the pictures inside it.
    return Promise.all(Array.prototype.map.call(copy.querySelectorAll('image'), function (image) {
      var href = image.getAttribute('href') || image.getAttributeNS(XLINK, 'href');
      if (!href || href.indexOf('data:') === 0) return null;
      return inlined(new URL(href, document.baseURI).href).catch(function () { return ''; }).then(function (data) {
        image.removeAttributeNS(XLINK, 'href');
        image.setAttribute('href', data);
      });
    })).then(function () {
      var picture = new Image();
      return new Promise(function (resolve, reject) {
        picture.onload = function () { resolve(picture); };
        picture.onerror = reject;
        picture.src = 'data:image/svg+xml;charset=utf-8,' +
          encodeURIComponent(new XMLSerializer().serializeToString(copy));
      });
    });
  }

  function draw(drawing) {
    said = 'wait';
    var caption = captionOf(drawing);
    var box = drawing.getBoundingClientRect();
    var scale = LONGEST / Math.max(box.width, box.height);
    var width = Math.round(box.width * scale);
    var height = Math.round(box.height * scale);
    var file = drawing.localName === 'img';
    var paper = file ? '#fff' : paperBehind(drawing);
    (file ? Promise.resolve(drawing) : standalone(drawing, width, height)).then(function (picture) {
      var canvas = document.createElement('canvas');
      canvas.width = width;
      canvas.height = height;
      var context = canvas.getContext('2d');
      context.fillStyle = paper;
      context.fillRect(0, 0, width, height);
      context.drawImage(picture, 0, 0, width, height);
      said = JSON.stringify({ caption: caption, png: canvas.toDataURL('image/png').split(',')[1] });
    }).catch(function () {
      said = JSON.stringify({ caption: caption });
    });
  }

  window.addEventListener('pointerdown', function (event) {
    fingers = event.isPrimary === false ? fingers + 1 : 1;
    down = { x: event.clientX, y: event.clientY, at: Date.now() };
    if (said !== 'wait') said = '';
  }, true);

  window.addEventListener(kind, function (event) {
    if (ours || event.button > 0) return;
    if (ios && (!down || fingers > 1 || Date.now() - down.at > 500 ||
      Math.abs(event.clientX - down.x) > 10 || Math.abs(event.clientY - down.y) > 10)) return;
    var selection = window.getSelection();
    var drawing = selection && !selection.isCollapsed ? null : drawingAt(event.target);
    if (!drawing) {
      said = 'none';
      return;
    }
    event.preventDefault();
    event.stopImmediatePropagation();
    draw(drawing);
    if (!ios) return;
    // Readium has seen the finger come down, so it hears it lift: in the
    // middle, where it turns nothing. The app puts its controls back.
    ours = true;
    try {
      document.body.dispatchEvent(new PointerEvent('pointerup', {
        bubbles: true, cancelable: true, composed: true, view: window,
        clientX: window.innerWidth / 2, clientY: window.innerHeight / 2, button: event.button, buttons: event.buttons,
        pointerId: event.pointerId, pointerType: event.pointerType, isPrimary: event.isPrimary,
      }));
    } finally {
      ours = false;
    }
  }, true);
})();
