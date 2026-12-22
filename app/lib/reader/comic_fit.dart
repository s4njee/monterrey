// How a comic page fits the screen in the app (B8.1), with the web's names:
// web/src/reader/comicPages.ts comicWidth.
import 'dart:math';
import 'dart:ui' show Offset, Size;

enum ComicFit {
  page('Whole page'),
  width('Fit width'),
  height('Fit height'),
  original('Original size');

  const ComicFit(this.label);
  final String label;

  static ComicFit saved(String? name) =>
      values.where((value) => value.name == name).firstOrNull ?? page;
}

/// The size of the pages shown together, side by side at one height: [aspects]
/// are their widths over heights; [natural] the first page's height in pixels,
/// if known, for Original size.
Size fittedSize(
  ComicFit fit,
  Size view,
  List<double> aspects, {
  double? natural,
}) {
  final aspect = aspects.fold(0.0, (sum, a) => sum + a);
  if (aspect <= 0 || view.isEmpty) return view;
  final height = switch (fit) {
    ComicFit.page => min(view.height, view.width / aspect),
    ComicFit.width => view.width / aspect,
    ComicFit.height => view.height,
    ComicFit.original => natural ?? min(view.height, view.width / aspect),
  };
  return Size(height * aspect, height);
}

/// Where the view sits over pages [content] large, drawn at [scale]: the
/// translation of their top left corner, which is never positive.
class PageScroll {
  const PageScroll(this.view, this.content, this.scale);
  final Size view;

  /// At least the view's size: smaller pages are centred in it.
  final Size content;
  final double scale;

  double get minX => min(0, view.width - content.width * scale);
  double get minY => min(0, view.height - content.height * scale);
  bool get overflows => minX < -0.5 || minY < -0.5;

  /// Where reading begins: the top corner on the side the comic reads from.
  Offset start({required bool rtl}) => Offset(rtl ? minX : 0, 0);

  /// Where a page read backwards into is shown: its last corner.
  Offset end({required bool rtl}) => Offset(rtl ? 0 : minX, minY);

  bool atStart(Offset at, {required bool rtl}) =>
      rtl ? at.dx <= minX + 0.5 : at.dx >= -0.5;
  bool atEnd(Offset at, {required bool rtl}) =>
      rtl ? at.dx >= -0.5 : at.dx <= minX + 0.5;

  /// The next view in reading order — across a row in the comic's direction,
  /// then down to the start of the next — or null at the end of the page.
  Offset? next(Offset at, {required bool rtl}) {
    final stepX = view.width * 0.9;
    final stepY = view.height * 0.9;
    if (!atEnd(at, rtl: rtl)) {
      final x = rtl ? min(0.0, at.dx + stepX) : max(minX, at.dx - stepX);
      return Offset(x, at.dy);
    }
    if (at.dy > minY + 0.5) {
      return Offset(start(rtl: rtl).dx, max(minY, at.dy - stepY));
    }
    return null;
  }

  /// The view before, in reading order, or null at the start of the page.
  Offset? previous(Offset at, {required bool rtl}) {
    final stepX = view.width * 0.9;
    final stepY = view.height * 0.9;
    if (!atStart(at, rtl: rtl)) {
      final x = rtl ? max(minX, at.dx - stepX) : min(0.0, at.dx + stepX);
      return Offset(x, at.dy);
    }
    if (at.dy < -0.5) {
      return Offset(end(rtl: rtl).dx, min(0.0, at.dy + stepY));
    }
    return null;
  }
}
