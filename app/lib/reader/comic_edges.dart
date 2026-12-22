import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import 'spreads.dart';

/// What is behind a comic's pages (B8.7), chosen per comic on this device.
enum ComicBackground {
  theme('Reading theme'),
  black('Black'),
  white('White'),
  paper('Paper'),
  edge('Match the page edge');

  const ComicBackground(this.label);
  final String label;

  static ComicBackground saved(String? name) =>
      values.where((value) => value.name == name).firstOrNull ?? theme;
}

/// The part of a page shown when its border is trimmed, as fractions of its
/// width and height.
typedef Crop = ({double left, double top, double right, double bottom});

const Crop wholePage = (left: 0, top: 0, right: 1, bottom: 1);

/// A page's edge colour and its plain border, read from its pixels.
class PageEdges {
  const PageEdges(this.color, this.crop, this.aspectRatio);
  final Color color;
  final Crop crop;

  /// The page's width over its height, as read.
  final double aspectRatio;

  bool get trims => crop != wholePage;

  /// The trimmed page's width over its height.
  double get trimmedAspectRatio =>
      aspectRatio * (crop.right - crop.left) / (crop.bottom - crop.top);
}

// The same rules as the web reader (web/src/reader/comicEdges.ts): a border row
// or column is almost all white or almost all black, and no side loses more than
// a fifth of the page.
const _white = 228;
const _black = 36;
const _plain = 0.985;
const _most = 0.2;

/// Reads the edge colour and the white or black border of a page from its
/// RGBA pixels. Trimming only hides the border; the file is never changed.
PageEdges pageEdges(Uint8List data, int width, int height) {
  final aspect = height == 0 ? 1.0 : width / height;
  if (width < 8 || height < 8) {
    return PageEdges(const Color(0xFF000000), wholePage, aspect);
  }
  double brightness(int i) => (data[i] + data[i + 1] + data[i + 2]) / 3;
  var r = 0, g = 0, b = 0, n = 0, light = 0, dark = 0;
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      if (x > 1 && x < width - 2 && y > 1 && y < height - 2) {
        x = width - 3;
        continue;
      }
      final i = (y * width + x) * 4;
      r += data[i];
      g += data[i + 1];
      b += data[i + 2];
      n++;
      final v = brightness(i);
      if (v >= _white) {
        light++;
      } else if (v <= _black) {
        dark++;
      }
    }
  }
  final color = Color.fromARGB(
    255,
    (r / n).round(),
    (g / n).round(),
    (b / n).round(),
  );
  final bool Function(double)? isBorder = light >= n / 2
      ? (v) => v >= _white - 12
      : dark >= n / 2
      ? (v) => v <= _black + 12
      : null;
  if (isBorder == null) return PageEdges(color, wholePage, aspect);
  bool plain(int count, int Function(int) at) {
    var hits = 0;
    for (var k = 0; k < count; k++) {
      if (isBorder(brightness(at(k)))) hits++;
    }
    return hits >= count * _plain;
  }

  bool row(int y) => plain(width, (x) => (y * width + x) * 4);
  bool column(int x) => plain(height, (y) => (y * width + x) * 4);
  // A blank page, plain through the middle both ways, stays whole.
  if (row(height ~/ 2) && column(width ~/ 2)) {
    return PageEdges(color, wholePage, aspect);
  }
  final maxY = (height * _most).floor();
  final maxX = (width * _most).floor();
  var top = 0, bottom = 0, left = 0, right = 0;
  while (top < maxY && row(top)) {
    top++;
  }
  while (bottom < maxY && row(height - 1 - bottom)) {
    bottom++;
  }
  while (left < maxX && column(left)) {
    left++;
  }
  while (right < maxX && column(width - 1 - right)) {
    right++;
  }
  // Keep a pixel of the border, so the art isn't cut by rounding.
  int keep(int n) => n > 0 ? n - 1 : 0;
  return PageEdges(color, (
    left: keep(left) / width,
    top: keep(top) / height,
    right: 1 - keep(right) / width,
    bottom: 1 - keep(bottom) / height,
  ), aspect);
}

/// Decodes a small copy of a page and reads its edges; null if it can't be
/// decoded here.
Future<PageEdges?> readPageEdges(Uint8List bytes) async {
  try {
    final codec = await ui.instantiateImageCodec(bytes, targetWidth: 160);
    final frame = await codec.getNextFrame();
    codec.dispose();
    final image = frame.image;
    final pixels = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    final edges = pixels == null
        ? null
        : pageEdges(pixels.buffer.asUint8List(), image.width, image.height);
    image.dispose();
    return edges;
  } catch (_) {
    return null;
  }
}

/// The colour behind the pages, or null to follow the reading theme.
Color? comicBackgroundColor(
  ComicBackground choice, {
  Color? edge,
  required Color paper,
}) => switch (choice) {
  ComicBackground.black => const Color(0xFF000000),
  ComicBackground.white => const Color(0xFFFFFFFF),
  ComicBackground.paper => paper,
  ComicBackground.edge => edge,
  ComicBackground.theme => null,
};

/// Shows only the crop of a page drawn by [child], scaled to fit.
class CroppedPage extends StatelessWidget {
  const CroppedPage({
    super.key,
    required this.crop,
    required this.aspectRatio,
    required this.child,
  });
  final Crop crop;

  /// The whole page's width over its height.
  final double aspectRatio;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    // A page 1000 units wide, of the page's shape.
    const width = 1000.0;
    final height = width / aspectRatio;
    return FittedBox(
      child: ClipRect(
        child: SizedBox(
          width: width * (crop.right - crop.left),
          height: height * (crop.bottom - crop.top),
          child: OverflowBox(
            alignment: Alignment.topLeft,
            minWidth: width,
            maxWidth: width,
            minHeight: height,
            maxHeight: height,
            child: Transform.translate(
              offset: Offset(-crop.left * width, -crop.top * height),
              child: SizedBox(width: width, height: height, child: child),
            ),
          ),
        ),
      ),
    );
  }
}

/// Half of [crop], for a split page (B8.8); [crop] itself for any other part.
Crop cropPart(Crop crop, WidePart part) {
  final middle = (crop.left + crop.right) / 2;
  return switch (part) {
    WidePart.left => (
      left: crop.left,
      top: crop.top,
      right: middle,
      bottom: crop.bottom,
    ),
    WidePart.right => (
      left: middle,
      top: crop.top,
      right: crop.right,
      bottom: crop.bottom,
    ),
    _ => crop,
  };
}
