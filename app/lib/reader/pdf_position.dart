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
