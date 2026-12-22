import 'dart:math';

import 'package:flutter/foundation.dart';

import '../data/models.dart';

/// A part of a page, as fractions of its width and height.
@immutable
class PageBox {
  const PageBox(this.left, this.top, this.right, this.bottom);

  final double left;
  final double top;
  final double right;
  final double bottom;

  static const all = PageBox(0, 0, 1, 1);

  double get width => right - left;
  double get height => bottom - top;
  List<double> get sides => [left, top, right, bottom];

  static PageBox? parse(Object? raw) {
    if (raw is! List || raw.length != 4 || raw.any((v) => v is! num)) {
      return null;
    }
    final s = [for (final v in raw) (v as num).toDouble()];
    if (s.any((v) => !(v >= 0 && v <= 1)) || s[2] <= s[0] || s[3] <= s[1]) {
      return null;
    }
    return PageBox(s[0], s[1], s[2], s[3]);
  }

  @override
  bool operator ==(Object other) =>
      other is PageBox && listEquals(other.sides, sides);

  @override
  int get hashCode => Object.hashAll(sides);
}

/// Where a page's ink is: [box], or [whole] when it runs to the edges.
class PageInk {
  const PageInk(PageBox this.box) : whole = false;
  const PageInk.whole() : box = null, whole = true;

  final PageBox? box;
  final bool whole;
}

/// A side of a page, for adjusting a crop by hand.
enum PageSide {
  top('Top'),
  bottom('Bottom'),
  left('Left'),
  right('Right');

  const PageSide(this.label);

  final String label;

  /// How much of the page [box] cuts from this side.
  double cut(PageBox box) => switch (this) {
    top => box.top,
    bottom => 1 - box.bottom,
    left => box.left,
    right => 1 - box.right,
  };

  /// [box] with [amount] cut from this side; the opposite side stays, and at
  /// least [cropLeast] is left between them.
  PageBox move(PageBox box, double amount) {
    double tidy(double v) => (v.clamp(0.0, 1.0) * 10000).round() / 10000;
    return switch (this) {
      top => PageBox(
        box.left,
        tidy(min(amount, box.bottom - cropLeast)),
        box.right,
        box.bottom,
      ),
      bottom => PageBox(
        box.left,
        box.top,
        box.right,
        tidy(max(1 - amount, box.top + cropLeast)),
      ),
      left => PageBox(
        tidy(min(amount, box.right - cropLeast)),
        box.top,
        box.right,
        box.bottom,
      ),
      right => PageBox(
        box.left,
        box.top,
        tidy(max(1 - amount, box.left + cropLeast)),
        box.bottom,
      ),
    };
  }
}

/// How wide a page is drawn to be read, in pixels.
const cropReadWidth = 200;

/// The least that stays of a page's width or height.
const cropLeast = 0.3;

/// Kept around the text, of the page's width or height.
const _air = 0.015;

/// What's shown of a PDF's pages with the margins cropped (backlog B6.4): the
/// odd and the even pages' own part, and the pages left whole. Only the view
/// changes, never the file. The web reader has the same
/// (web/src/reader/pdfCrop.ts); the cases are in design/pdf-crop.json.
@immutable
class PdfCrop {
  const PdfCrop({
    required this.odd,
    required this.even,
    this.whole = const [],
    this.on = true,
  });

  /// One crop for the odd pages and one for the even, big enough for all the
  /// ink read and the same size, so the text doesn't change size from page to
  /// page. A blank page in [pages] is null.
  factory PdfCrop.find(Map<int, PageInk?> pages) {
    PageBox? around({required bool odd}) {
      PageBox? all;
      for (final MapEntry(key: page, value: ink) in pages.entries) {
        final box = ink?.box;
        if (box == null || page.isOdd != odd) continue;
        all = all == null
            ? box
            : PageBox(
                min(all.left, box.left),
                min(all.top, box.top),
                max(all.right, box.right),
                max(all.bottom, box.bottom),
              );
      }
      return all == null
          ? null
          : PageBox(
              max(0, all.left - _air),
              max(0, all.top - _air),
              min(1, all.right + _air),
              min(1, all.bottom + _air),
            );
    }

    final odd = around(odd: true) ?? around(odd: false) ?? PageBox.all;
    final even = around(odd: false) ?? odd;
    final width = max(cropLeast, max(odd.width, even.width));
    final height = max(cropLeast, max(odd.height, even.height));
    (double, double) place(double from, double to, double size) {
      double tidy(double v) => (v * 10000).round() / 10000;
      final start = ((from + to - size) / 2).clamp(0.0, 1.0 - size);
      return (tidy(start), tidy(start + size));
    }

    PageBox grown(PageBox box) {
      final (left, right) = place(box.left, box.right, width);
      final (top, bottom) = place(box.top, box.bottom, height);
      return PageBox(left, top, right, bottom);
    }

    return PdfCrop(
      odd: grown(odd),
      even: grown(even),
      whole: [
        for (final MapEntry(key: page, value: ink) in pages.entries)
          if (ink?.whole ?? false) page,
      ],
    );
  }

  final PageBox odd;
  final PageBox even;
  final List<int> whole;

  /// Whether pages are cropped now. Off keeps what was found or set.
  final bool on;

  PageBox side({required bool odd}) => odd ? this.odd : even;

  /// What's shown of [page].
  PageBox of(int page) =>
      whole.contains(page) ? PageBox.all : side(odd: page.isOdd);

  PdfCrop copyWith({PageBox? odd, PageBox? even, bool? on}) => PdfCrop(
    odd: odd ?? this.odd,
    even: even ?? this.even,
    whole: whole,
    on: on ?? this.on,
  );

  Json toJson() => {
    'on': on,
    'odd': odd.sides,
    'even': even.sides,
    'whole': whole,
  };

  static PdfCrop? parse(Object? raw) {
    if (raw is! Map) return null;
    final odd = PageBox.parse(raw['odd']);
    final even = PageBox.parse(raw['even']);
    if (odd == null || even == null) return null;
    return PdfCrop(
      odd: odd,
      even: even,
      whole: [...?(raw['whole'] as List?)?.whereType<int>()],
      on: raw['on'] == true,
    );
  }
}

/// The pages read to find a book's text area: all of a short one, else pairs
/// spread through it.
List<int> cropSample(int count) {
  if (count <= 24) return [for (var page = 1; page <= count; page++) page];
  final step = (count / 24).ceil() * 2;
  return [
    for (var i = 0; i < 12; i++) ...[i * step + 1, i * step + 2],
  ].where((page) => page <= count).toList();
}

/// Finds a page's ink from its brightness, row by row; null for a blank page.
PageInk? inkBox(Uint8List light, int width, int height) {
  final counts = List.filled(256, 0);
  for (final v in light) {
    counts[v]++;
  }
  // Most of a page is paper, whatever its shade.
  var paper = 0;
  for (var v = 1; v < 256; v++) {
    if (counts[v] > counts[paper]) paper = v;
  }
  var plain = 0;
  for (var v = max(0, paper - 12); v <= min(255, paper + 12); v++) {
    plain += counts[v];
  }
  if (plain < light.length * 0.35) return const PageInk.whole();

  /// Marks in each row and column of a part of the page.
  (List<int>, List<int>) count(int x0, int y0, int x1, int y1) {
    final rows = List.filled(height, 0);
    final columns = List.filled(width, 0);
    for (var y = y0; y < y1; y++) {
      for (var x = x0; x < x1; x++) {
        if ((light[y * width + x] - paper).abs() <= 40) continue;
        rows[y]++;
        columns[x]++;
      }
    }
    return (rows, columns);
  }

  // Up to a twentieth of the page may be a scanner's dark edge, not text.
  int edge(Iterable<int> lines, int across) {
    final most = lines.length ~/ 20;
    final n = lines.take(most).takeWhile((c) => c > across * 0.6).length;
    return n == most ? 0 : n;
  }

  final (allRows, allColumns) = count(0, 0, width, height);
  final (rows, columns) = count(
    edge(allColumns, height),
    edge(allRows, width),
    width - edge(allColumns.reversed, height),
    height - edge(allRows.reversed, width),
  );
  // Two marks in a line are text, one is dust.
  final top = rows.indexWhere((n) => n > 1);
  final left = columns.indexWhere((n) => n > 1);
  if (top < 0 || left < 0) return null;
  final bottom = rows.lastIndexWhere((n) => n > 1) + 1;
  final right = columns.lastIndexWhere((n) => n > 1) + 1;
  final box = PageBox(
    left / width,
    top / height,
    right / width,
    bottom / height,
  );
  final near = [
    box.left,
    box.top,
    1 - box.right,
    1 - box.bottom,
  ].where((gap) => gap < 0.02).length;
  return near >= 3 ? const PageInk.whole() : PageInk(box);
}
