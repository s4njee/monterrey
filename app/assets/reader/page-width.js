// Keeps Readium's page as wide as the window. Readium for Android lays pages
// out from its own copy of the width (--RS__viewportWidth) and refreshes that
// copy when the body changes size, but the copy also fixes the body's size. So
// a width that changes in steps, as when the settings sidebar opens and the
// margins slide, could stick at a step on the way: pages then stopped between
// two columns. Passing on every resize changes the body, and Readium refreshes
// its copy and lines the page up.
(function () {
  if (window.__cafePageWidth) return;
  window.__cafePageWidth = true;
  window.addEventListener('resize', function () {
    if (!window.Android || !window.Android.getViewportWidth) return;
    // The form Readium writes, in the screen's own pixels.
    var width = 'calc(' + window.Android.getViewportWidth() + 'px / ' + window.devicePixelRatio + ')';
    var style = document.documentElement.style;
    if (style.getPropertyValue('--RS__viewportWidth').trim() === width) return;
    style.setProperty('--RS__viewportWidth', width, 'important');
  });
})();
