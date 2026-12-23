// Highlighting with a pencil (B7.5). Readium takes a pencil's drag for a page
// turn or a scroll, as it does a finger's, so the app keeps those drags from
// it (lib/reader/pencil.dart) and tells the page where the pencil is. The page
// marks whole words from where it came down to where it is, and at the end says
// which they were.
(function () {
  if (window.__cafePencil) return;
  var NAME = 'cafe-pencil';
  var AROUND = 100; // characters kept before and after, as for selected text
  var first = null;
  var range = null;
  var clearing = 0;

  // The word at a place in the window, or null away from any text.
  function wordAt(x, y, near) {
    var caret = document.caretRangeFromPoint && document.caretRangeFromPoint(x, y);
    var node = caret && caret.startContainer;
    if (!node || node.nodeType !== 3 || !/\S/.test(node.data)) return null;
    var word = around(node, caret.startOffset);
    if (!near) return word;
    // A pencil put down beside the text isn't on its nearest word.
    var line = parseFloat(getComputedStyle(node.parentElement).fontSize) || 16;
    var on = Array.prototype.some.call(word.getClientRects(), function (box) {
      return x >= box.left - line && x <= box.right + line && y >= box.top - line / 2 && y <= box.bottom + line / 2;
    });
    return on ? word : null;
  }

  function around(node, offset) {
    var text = node.data;
    var start = Math.min(offset, text.length);
    var end = start;
    var words = window.Intl && Intl.Segmenter &&
      new Intl.Segmenter(document.documentElement.lang || undefined, { granularity: 'word' }).segment(text);
    var at = words && text.length ? words.containing(Math.min(offset, text.length - 1)) : null;
    if (at && !at.isWordLike && offset > 0) at = words.containing(offset - 1);
    if (at && at.isWordLike) {
      start = at.index;
      end = start + at.segment.length;
    } else if (!words) {
      while (start > 0 && /\S/.test(text[start - 1])) start--;
      while (end < text.length && /\S/.test(text[end])) end++;
    }
    var word = document.createRange();
    word.setStart(node, start);
    word.setEnd(node, end);
    return word;
  }

  function between(a, b) {
    var all = document.createRange();
    var forward = a.compareBoundaryPoints(Range.START_TO_START, b) <= 0;
    all.setStart((forward ? a : b).startContainer, (forward ? a : b).startOffset);
    var last = a.compareBoundaryPoints(Range.END_TO_END, b) >= 0 ? a : b;
    all.setEnd(last.endContainer, last.endOffset);
    return all;
  }

  function show() {
    // Older web views show the highlight only once it's saved.
    if (!window.CSS || !CSS.highlights || !window.Highlight) return;
    if (!document.getElementById(NAME)) {
      var style = document.createElement('style');
      style.id = NAME;
      style.textContent = '::highlight(' + NAME + ') { background-color: rgba(230, 180, 90, .45); }';
      (document.head || document.documentElement).appendChild(style);
    }
    CSS.highlights.set(NAME, new Highlight(range));
  }

  function clear() {
    clearTimeout(clearing);
    first = range = null;
    if (window.CSS && CSS.highlights) CSS.highlights.delete(NAME);
  }

  function selected() {
    var text = range.toString();
    if (!text.trim()) return '';
    var before = document.createRange();
    before.selectNodeContents(document.body);
    before.setEnd(range.startContainer, range.startOffset);
    var after = document.createRange();
    after.selectNodeContents(document.body);
    after.setStart(range.endContainer, range.endOffset);
    return JSON.stringify({
      before: before.toString().slice(-AROUND), highlight: text, after: after.toString().slice(0, AROUND),
    });
  }

  // 'start' answers 'true' on text. 'end' answers with the text and what's
  // around it, as JSON. Anything else answers ''.
  window.__cafePencil = function (step, x, y) {
    if (step === 'start') {
      clear();
      first = wordAt(x, y, true);
      if (!first) return '';
      range = between(first, first);
      show();
      return 'true';
    }
    if (!first) return '';
    var word = step === 'cancel' ? null : wordAt(x, y, false);
    if (word) {
      range = between(first, word);
      show();
    }
    if (step === 'move') return '';
    var answer = step === 'end' ? selected() : '';
    first = null;
    // The saved highlight is drawn in a moment.
    clearing = setTimeout(clear, answer ? 800 : 0);
    return answer;
  };
})();
