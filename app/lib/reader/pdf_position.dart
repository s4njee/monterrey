import '../data/models.dart';

/// The href PDF positions use on every client (the server stores PDFs under it).
const pdfHref = 'publication.pdf';

/// Where a reader is in a PDF: the page as the position, the same on the web.
Json pdfLocator(int page, int total) => {
  'href': pdfHref,
  'type': 'application/pdf',
  'locations': {
    'position': page,
    'fragments': ['page=$page'],
    'progression': 0,
    'totalProgression': total > 0 ? page / total : 0,
  },
};

/// The page a saved position points at (1-based), from any client: its
/// position, else a `page=` fragment, else its progress through the book.
int? pdfPage(Json? locator, int total) {
  if (locator == null || total < 1) return null;
  int clamp(num page) => page.round().clamp(1, total);
  final locations = locator['locations'] as Json? ?? {};
  if (locations['position'] case final num position when position > 0) {
    return clamp(position);
  }
  final fragments = [
    ...(locations['fragments'] as List? ?? []).whereType<String>(),
    if (locations['fragment'] case final String fragment) fragment,
    (locator['href'] as String? ?? '').split('#').skip(1).join(),
  ];
  for (final fragment in fragments) {
    final match = RegExp(r'^page=(\d+)').firstMatch(fragment);
    if (match != null) return clamp(int.parse(match.group(1)!));
  }
  if (locations['totalProgression'] case final num progress when progress > 0) {
    return clamp(progress * total);
  }
  return null;
}

/// Where a passage of a PDF is, for a highlight every client can place (B6.5):
/// its page, and its lines' boxes as [left, top, right, bottom] fractions of
/// the whole page. The web's is the same (web/src/reader/pdfHighlights.ts).
Json pdfPassage(
  int page,
  int total, {
  required List<List<double>> rects,
  required String text,
  String before = '',
  String after = '',
}) {
  double tidy(double v) => (v.clamp(0.0, 1.0) * 1e5).round() / 1e5;
  final place = pdfLocator(page, total);
  return {
    ...place,
    'locations': {
      ...place['locations'] as Json,
      'rects': [
        for (final line in rects.take(200)) [for (final v in line) tidy(v)],
      ],
    },
    'text': {'before': before, 'highlight': text, 'after': after},
  };
}

/// The lines to draw for a highlight from any client; none when it only names
/// its page.
List<List<double>> pdfRects(Json locator) {
  final rects = (locator['locations'] as Json?)?['rects'];
  if (rects is! List) return const [];
  return [
    for (final line in rects.take(200))
      if (line is List && line.length == 4 && line.every((v) => v is num))
        if ([for (final v in line) (v as num).toDouble()] case final sides
            when sides.every((v) => v >= 0 && v <= 1) &&
                sides[2] > sides[0] &&
                sides[3] > sides[1])
          sides,
  ];
}
