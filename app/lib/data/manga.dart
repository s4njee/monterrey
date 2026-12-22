import 'models.dart';

// The Manga page's lists, from the server (backlog B9.6; server/internal/freecomics).

/// A manga or webtoon its publisher lets anyone read free, on its own site.
typedef MangaSeries = ({
  int id,
  String title,
  String publisher,

  /// The page on each service offering it in the reader's country.
  Map<String, String> links,
  bool followed,
});

class MangaListing {
  MangaListing.fromJson(Json json)
    : country = json['country'] as String? ?? '',
      countries = (json['countries'] as List? ?? []).cast<String>(),
      follows = (json['follows'] as List? ?? []).cast<int>(),
      services = [
        for (final s in (json['services'] as List? ?? []).cast<Json>())
          if (s['available'] == true)
            (name: s['name'] as String, about: s['about'] as String? ?? ''),
      ],
      series = [
        for (final s in (json['series'] as List? ?? []).cast<Json>())
          (
            id: s['id'] as int,
            title: s['title'] as String,
            publisher: s['publisher'] as String? ?? '',
            links: {
              for (final name in (s['services'] as List).cast<String>())
                if ((s['links'] as Json?)?[name] case final String url)
                  name: url,
            },
            followed: s['followed'] == true,
          ),
      ];

  final String country;
  final List<String> countries;

  /// Followed series, newest first.
  final List<int> follows;
  final List<({String name, String about})> services;
  final List<MangaSeries> series;
}

/// A comic to keep: in the public domain, or openly licensed.
class FreeComic {
  FreeComic.fromJson(Json json)
    : id = json['id'] as String,
      title = json['title'] as String,
      author = json['author'] as String? ?? '',
      year = json['year'] as int?,
      number = json['number'] as int?,
      size = json['size'] as int?,
      isNew = json['new'] == true,
      bookId = json['bookId'] as String?,
      downloading = json['state'] == 'downloading',
      error = json['error'] as String?;

  final String id;
  final String title;
  final String author;
  final int? year;
  final int? number;
  final int? size;

  /// Came out after the reader followed the series.
  final bool isNew;

  /// Set once it's in the library.
  final String? bookId;
  final bool downloading;
  final String? error;
}

class FreeShelf {
  FreeShelf.fromJson(Json json)
    : id = json['id'] as String,
      title = json['title'] as String,
      about = json['about'] as String? ?? '',
      page = json['page'] as String,
      source = json['source'] as String,
      licence = (json['licence'] as Json)['name'] as String,
      licenceUrl = (json['licence'] as Json)['url'] as String,
      followable = json['followable'] == true,
      followed = json['followed'] == true,
      unavailable = json['unavailable'] == true,
      items = [
        for (final item in (json['items'] as List? ?? []).cast<Json>())
          FreeComic.fromJson(item),
      ];

  final String id;
  final String title;
  final String about;
  final String page;
  final String source;
  final String licence;
  final String licenceUrl;

  /// Still published, so it can be followed.
  final bool followable;
  final bool followed;

  /// The newest issues couldn't be looked up.
  final bool unavailable;
  final List<FreeComic> items;
}

class FreeListing {
  FreeListing.fromJson(Json json)
    : canDownload = json['canDownload'] == true,
      shelves = [
        for (final shelf in (json['shelves'] as List? ?? []).cast<Json>())
          FreeShelf.fromJson(shelf),
      ];

  /// Whether this reader manages the server, and it takes uploads.
  final bool canDownload;
  final List<FreeShelf> shelves;
}

const _countries = {
  'AU': 'Australia',
  'CA': 'Canada',
  'GB': 'United Kingdom',
  'IE': 'Ireland',
  'IN': 'India',
  'NZ': 'New Zealand',
  'PH': 'Philippines',
  'SG': 'Singapore',
  'US': 'United States',
  'ZA': 'South Africa',
  'ZZ': 'Somewhere else',
};

String countryName(String code) => _countries[code] ?? code;
