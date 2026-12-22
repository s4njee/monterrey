import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'comic_edges.dart';

// Gutters are the page's paper, which on an old scan is cream or yellowed and
// not even across the page: any pale, barely coloured pixel; or black.
const _black = 36;
const _light = 150;
const _paperBrightness = 200;
const _paperTint = 75;
// A gutter row or column: a speck of dust or a scanner line doesn't stop it.
const _plainShare = 0.97;

typedef _Box = ({int x0, int y0, int x1, int y1});

/// The panels of a comic page in reading order, as parts of the page (B8.11),
/// found by cutting it along its gutters: across first, then down, then each
/// piece again. A page without at least two clear panels gives none, and is
/// shown whole. The Dart port of the web's findPanels; both run
/// design/panels.json. Pixels are RGBA.
List<Crop> findPanels(Uint8List data, int width, int height, bool rtl) {
  if (width < 16 || height < 16) return const [];
  int at(int x, int y) => (y * width + x) * 4;
  // Light or dark gutters: whichever the outermost two pixels mostly are.
  var lights = 0, darks = 0;
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      if (x > 1 && x < width - 2 && y > 1 && y < height - 2) continue;
      final i = at(x, y);
      if ((data[i] + data[i + 1] + data[i + 2]) / 3 >= _light) {
        lights++;
      } else if (max(data[i], max(data[i + 1], data[i + 2])) <= _black) {
        darks++;
      }
    }
  }
  final darkGutters = darks > lights;
  final gutter = Uint8List(width * height);
  for (var p = 0; p < width * height; p++) {
    final i = p * 4;
    final high = max(data[i], max(data[i + 1], data[i + 2]));
    final low = min(data[i], min(data[i + 1], data[i + 2]));
    final plain = darkGutters
        ? high <= _black
        : (data[i] + data[i + 1] + data[i + 2]) / 3 >= _paperBrightness &&
              high - low <= _paperTint;
    gutter[p] = plain ? 1 : 0;
  }
  bool rowPlain(int y, _Box b) {
    var n = 0;
    for (var x = b.x0; x < b.x1; x++) {
      n += gutter[y * width + x];
    }
    return n >= _plainShare * (b.x1 - b.x0);
  }

  bool columnPlain(int x, _Box b) {
    var n = 0;
    for (var y = b.y0; y < b.y1; y++) {
      n += gutter[y * width + x];
    }
    return n >= _plainShare * (b.y1 - b.y0);
  }

  // Gutters on old comics are thin: 2 px in a 480 px copy.
  final minGap = max(2, (min(width, height) * 0.004).round());
  List<(int, int)> stretches(int from, int to, bool Function(int) plain) {
    final out = <(int, int)>[];
    var start = -1, gap = 0;
    for (var n = from; n < to; n++) {
      if (plain(n)) {
        gap++;
        continue;
      }
      if (start < 0) {
        start = n;
      } else if (gap >= minGap) {
        out.add((start, n - gap));
        start = n;
      }
      gap = 0;
    }
    if (start >= 0) out.add((start, to - gap));
    return out;
  }

  // The piece of a box that isn't paper all round.
  _Box? shrink(_Box box) {
    var (x0, y0, x1, y1) = (box.x0, box.y0, box.x1, box.y1);
    _Box now() => (x0: x0, y0: y0, x1: x1, y1: y1);
    while (y0 < y1 && rowPlain(y0, now())) {
      y0++;
    }
    while (y1 > y0 && rowPlain(y1 - 1, now())) {
      y1--;
    }
    while (x0 < x1 && columnPlain(x0, now())) {
      x0++;
    }
    while (x1 > x0 && columnPlain(x1 - 1, now())) {
      x1--;
    }
    return x1 > x0 && y1 > y0 ? now() : null;
  }

  bool paperAt(int x, int y) => gutter[y * width + x] == 1;
  final found = <_Box>[];
  void cut(_Box box, int depth) {
    final b = shrink(box);
    if (b == null) return;
    // A gutter runs between frames, so it's paper at both ends; a row across
    // the white inside of one frame meets the frame's sides.
    final rows = stretches(
      b.y0,
      b.y1,
      (y) => rowPlain(y, b) && paperAt(b.x0, y) && paperAt(b.x1 - 1, y),
    );
    if (rows.length > 1 && depth < 8) {
      for (final (y0, y1) in rows) {
        cut((x0: b.x0, y0: y0, x1: b.x1, y1: y1), depth + 1);
      }
      return;
    }
    final columns = stretches(
      b.x0,
      b.x1,
      (x) => columnPlain(x, b) && paperAt(x, b.y0) && paperAt(x, b.y1 - 1),
    );
    if (columns.length > 1 && depth < 8) {
      for (final (x0, x1) in rtl ? columns.reversed : columns) {
        cut((x0: x0, y0: b.y0, x1: x1, y1: b.y1), depth + 1);
      }
      return;
    }
    found.add(b);
  }

  cut((x0: 0, y0: 0, x1: width, y1: height), 0);
  // Specks and captions too small to read alone aren't panels.
  final panels = [
    for (final b in found)
      if (b.x1 - b.x0 >= width * 0.06 &&
          b.y1 - b.y0 >= height * 0.04 &&
          (b.x1 - b.x0) * (b.y1 - b.y0) >= width * height * 0.01)
        b,
  ];
  if (panels.length < 2) return const [];
  double round(double n) => double.parse(n.toStringAsFixed(4));
  return [
    for (final b in panels)
      (
        left: round(b.x0 / width),
        top: round(b.y0 / height),
        right: round(b.x1 / width),
        bottom: round(b.y1 / height),
      ),
  ];
}

/// Finds a page's panels in a 480 px copy of it; none if it can't be read.
Future<List<Crop>> readPanels(Uint8List bytes, bool rtl) async {
  try {
    final codec = await ui.instantiateImageCodec(bytes, targetWidth: 480);
    final frame = await codec.getNextFrame();
    codec.dispose();
    final image = frame.image;
    final pixels = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    final panels = pixels == null
        ? const <Crop>[]
        : findPanels(
            pixels.buffer.asUint8List(),
            image.width,
            image.height,
            rtl,
          );
    image.dispose();
    return panels;
  } catch (_) {
    return const [];
  }
}
