import 'package:crypto/crypto.dart';

import '../reader/comic_source.dart';
import 'api.dart';
import 'catalogs.dart';
import 'device_library.dart';
import 'local_library.dart';
import 'models.dart';
import 'session.dart';

// Reading a catalog's comic without downloading it (backlog B13.4). Its place and how
// it's shown are kept on this device, under an account of their own that never syncs.

class StreamedComics extends DeviceLibrary {
  StreamedComics(Session from)
    : _account = storageKey('${from.account}|catalogs'),
      super(from.local);

  final String _account;

  @override
  String get account => _account;

  @override
  Future<Book> detail(Book summary) async => withLocalState(summary);
}

/// Where the reader gets the pages of a comic that isn't in a library.
class StreamedPages {
  StreamedPages(this.api, this.catalog, this.link, int count)
    : pages = [
        for (var i = 0; i < count; i++) ComicPage({'index': i}),
      ];

  final MonterreyApi api;
  final String catalog;
  final String link;
  final List<ComicPage> pages;

  ComicBytes read(int width) =>
      (page) =>
          api.bytes(api.catalogComicPage(catalog, link, page.index, width));
}

/// [entry] as the reader wants a book, at the page its own server had it.
Book streamedBook(String catalog, CatalogEntry entry) {
  final pages = entry.pages!;
  final id = sha256.convert('$catalog\n${pages.href}'.codeUnits).toString();
  return Book({
    'id': 'stream-${id.substring(0, 32)}',
    'title': entry.title,
    'authors': entry.authors,
    'format': 'cbz',
    'pageCount': pages.count,
    // Not a file of ours, but nothing more to ask a server about.
    'file': {'name': entry.title},
    'state': {
      if (pages.at case final int at) 'locator': pageLocator(at, pages.count),
    },
  });
}

Json pageLocator(int page, int count) => {
  'href': 'page-${page + 1}',
  'type': 'image/jpeg',
  'locations': {
    'position': page + 1,
    'progression': 0,
    'totalProgression': (page + 1) / count,
  },
};
