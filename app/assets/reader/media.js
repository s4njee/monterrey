// Sound and film inside a book's pages (B15.6). A film plays in its place on an
// iPhone too, instead of over the whole screen. The app calls __cafeShown(path)
// as pages are shown: a page that isn't has its players stopped, since their
// controls can't be reached.
(function () {
  if (window.__cafeShown) return;

  function players() {
    return Array.prototype.slice.call(document.querySelectorAll('audio, video'));
  }

  window.__cafeShown = function (path) {
    var here = decodeURIComponent(window.location.pathname);
    if (here.slice(-path.length - 1) === '/' + path) return;
    players().forEach(function (player) {
      if (!player.paused) player.pause();
    });
  };

  // A voice, or the book's own recording, is about to read.
  window.__cafeQuiet = function () {
    window.__cafeShown('\n');
  };

  function inPlace() {
    players().forEach(function (player) {
      player.setAttribute('playsinline', '');
    });
  }
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', inPlace);
  else inPlace();
})();
