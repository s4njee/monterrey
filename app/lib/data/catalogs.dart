import 'dart:io';

import 'api.dart';
import 'models.dart';

// Other servers' catalogs, which this server reads for the app (backlog B13.3, B13.9;
// server/internal/catalogs). Links are for the server's own routes: they say nothing
// about a catalog's address, and are only sent back.

List<Json> _list(Object? value) => (value as List? ?? const []).cast<Json>();

class Catalog {
  Catalog.fromJson(Json json)
    : id = json['id'] as String,
      name = json['name'] as String,
      address = json['address'] as String? ?? '',
      user = json['user'] as String? ?? '',
      shared = json['shared'] as bool? ?? true;

  final String id;
  final String name;

  /// Its host and who the server signs in as, for admins.
  final String address;
  final String user;

  /// Whether readers see it, or only admins.
  final bool shared;
}

/// A catalog worth adding. [user] says what its user name is, when it needs one.
typedef CatalogSuggestion = ({
  String name,
  String url,
  String about,
  String user,
});

class CatalogListing {
  CatalogListing.fromJson(Json json)
    : catalogs = [for (final c in _list(json['catalogs'])) Catalog.fromJson(c)],
      canAdd = json['canAdd'] == true,
      suggestions = [
        for (final s in _list(json['suggestions']))
          (
            name: s['name'] as String,
            url: s['url'] as String,
            about: s['about'] as String? ?? '',
            user: s['user'] as String? ?? '',
          ),
      ];

  final List<Catalog> catalogs;
  final bool canAdd;
  final List<CatalogSuggestion> suggestions;
}

class CatalogLink {
  CatalogLink.fromJson(Json json)
    : title = json['title'] as String? ?? '',
      href = json['href'] as String,
      about = json['about'] as String? ?? '',
      count = json['count'] as int?,
      active = json['active'] == true;

  final String title;
  final String href;
  final String about;
  final int? count;

  /// A filter that's on.
  final bool active;
}

typedef CatalogFormat = ({String kind, String href, String label, int? size});

class CatalogEntry {
  CatalogEntry.fromJson(Json json)
    : title = json['title'] as String? ?? '',
      authors = (json['authors'] as List? ?? const []).cast<String>(),
      summary = json['summary'] as String? ?? '',
      cover = json['cover'] as String?,
      open = json['open'] as String?,
      pages = switch (json['pages']) {
        {'href': final String href, 'count': final int count} when count > 0 =>
          (href: href, count: count, at: json['pages']['at'] as int?),
        _ => null,
      },
      progress = json['progress'] as int?,
      resume = json['resume'] == true,
      otherFormats = (json['otherFormats'] as List? ?? const []).cast<String>(),
      formats = [
        for (final f in _list(json['formats']))
          (
            kind: f['kind'] as String,
            href: f['href'] as String,
            label: f['label'] as String? ?? '',
            size: f['size'] as int?,
          ),
      ];

  final String title;
  final List<String> authors;
  final String summary;
  final String? cover;

  /// A page about it: a series' issues, or a book's formats.
  final String? open;

  /// A comic's pages, to read without downloading it (B13.4), and the page to
  /// go on from, counted from 0, when it was started on the catalog's server.
  final ({String href, int count, int? at})? pages;

  /// Percent read on the catalog's own server.
  final int? progress;

  /// The one the catalog offers to go on with.
  final bool resume;

  /// Files Cafe reads, best first, and the names of the others.
  final List<CatalogFormat> formats;
  final List<String> otherFormats;
}

class CatalogShelf {
  CatalogShelf.fromJson(Json json)
    : title = json['title'] as String? ?? '',
      href = json['href'] as String?,
      places = [
        for (final l in _list(json['navigation'])) CatalogLink.fromJson(l),
      ],
      entries = [
        for (final e in _list(json['entries'])) CatalogEntry.fromJson(e),
      ];

  final String title;

  /// The whole shelf, when this shows some of it.
  final String? href;
  final List<CatalogLink> places;
  final List<CatalogEntry> entries;
}

class CatalogPageData {
  CatalogPageData.fromJson(Json json)
    : title = json['title'] as String? ?? '',
      main = CatalogShelf.fromJson({...json, 'title': '', 'href': null}),
      groups = [
        for (final g in _list(json['groups'])) CatalogShelf.fromJson(g),
      ],
      filters = [
        for (final f in _list(json['facets']))
          (
            title: f['title'] as String,
            links: [for (final l in _list(f['links'])) CatalogLink.fromJson(l)],
          ),
      ],
      next = json['next'] as String?,
      previous = json['previous'] as String?,
      search = json['search'] as String?,
      canKeep = json['canKeep'] == true,
      canDownload = json['canDownload'] == true;

  final String title;
  final CatalogShelf main;
  final List<CatalogShelf> groups;
  final List<({String title, List<CatalogLink> links})> filters;
  final String? next;
  final String? previous;
  final String? search;

  /// Whether this reader may add its books to the server's library.
  final bool canKeep;

  /// Whether this reader may have its books on their own device.
  final bool canDownload;
}

/// How a book's download into the server's library stands.
typedef CatalogDownload = ({
  String id,
  bool running,
  String? bookId,
  String? error,
});

CatalogDownload readCatalogDownload(Json json) => (
  id: json['id'] as String,
  running: json['state'] == 'downloading',
  bookId: json['bookId'] as String?,
  error: json['error'] as String?,
);

/// What a catalog asks for when it wants a sign-in, from its own sign-in document.
class CatalogAsk {
  CatalogAsk.fromJson(Json json)
    : title = json['title'] as String? ?? '',
      description = json['description'] as String? ?? '',
      loginLabel = json['loginLabel'] as String? ?? '',
      passwordLabel = json['passwordLabel'] as String? ?? '',
      password = json['password'] == true,
      token = json['token'] == true;

  final String title;
  final String description;
  final String loginLabel;
  final String passwordLabel;
  final bool password;
  final bool token;
}

/// The catalog wants a sign-in, or a different one. Only an admin is asked.
class CatalogSignInNeeded extends AppError {
  const CatalogSignInNeeded(super.message, this.ask) : super(status: 403);
  final CatalogAsk ask;
}

extension CatalogApi on MonterreyApi {
  /// The server waits this long for another one, and a little more.
  static const _wait = Duration(seconds: 60);

  Future<Json> _ask(String path, {String method = 'GET', Object? data}) async {
    final (:status, data: body) = await answer(
      path,
      method: method,
      data: data,
      wait: _wait,
    );
    if (status >= 200 && status < 300) return body;
    final said = body['error'] as String? ?? '';
    final message = switch (status) {
      401 => 'Your session expired. Sign in again.',
      _ when said.isNotEmpty && said != 'not found' =>
        '${said[0].toUpperCase()}${said.substring(1)}.',
      404 => 'This server is an older version, without catalogs. Update it to see them here.',
      _ => 'The server could not complete the request. Try again.',
    };
    if (body['signIn'] case final Json ask) {
      throw CatalogSignInNeeded(message, CatalogAsk.fromJson(ask));
    }
    throw AppError(message, status: status);
  }

  String _at(String id) => '/api/catalogs/${Uri.encodeComponent(id)}';

  static String _query(Map<String, String> values) =>
      Uri(queryParameters: values).toString();

  Future<CatalogListing> catalogs() async =>
      CatalogListing.fromJson(await _ask('/api/catalogs'));

  /// Adds a catalog for everyone. [login] is `{user, password}`, `{token}` or empty.
  Future<Catalog> addCatalog(
    String address,
    String name,
    Map<String, String> login,
  ) async => Catalog.fromJson(
    await _ask(
      '/api/catalogs',
      method: 'POST',
      data: {'url': address, 'name': name, ...login},
    ),
  );

  Future<CatalogListing> updateCatalog(String id, Json changes) async =>
      CatalogListing.fromJson(
        await _ask(_at(id), method: 'PATCH', data: changes),
      );

  Future<CatalogListing> removeCatalog(String id) async =>
      CatalogListing.fromJson(await _ask(_at(id), method: 'DELETE'));

  Future<void> signInCatalog(
    String id,
    Map<String, String> login, {
    String? page,
  }) => _ask(
    '${_at(id)}/sign-in',
    method: 'POST',
    data: {...login, 'url': ?page},
  );

  Future<void> moveCatalog(String id, String address) =>
      _ask('${_at(id)}/address', method: 'POST', data: {'url': address});

  /// The page a link names, or the first one.
  Future<CatalogPageData> catalogPage(String id, [String? link]) async =>
      CatalogPageData.fromJson(
        await _ask(
          link == null
              ? '${_at(id)}/page'
              : '${_at(id)}/page${_query({'url': link})}',
        ),
      );

  Future<CatalogPageData> searchCatalog(
    String id,
    String words,
    String? link,
  ) async => CatalogPageData.fromJson(
    await _ask('${_at(id)}/search${_query({'q': words, 'link': ?link})}'),
  );

  String catalogCover(String id, String link) =>
      '${_at(id)}/cover${_query({'url': link})}';

  /// The address of one page of a comic, at most [width] pixels wide.
  String catalogComicPage(String id, String link, int page, int width) =>
      '${_at(id)}/pages/$page${_query({'url': link, 'w': '$width'})}';

  /// Starts adding a book to the server's library; [catalogDownload] says how it goes.
  Future<CatalogDownload> keepCatalogBook(
    String id,
    CatalogFormat format,
    String title,
  ) async => readCatalogDownload(
    await _ask(
      '${_at(id)}/read',
      method: 'POST',
      data: {'href': format.href, 'kind': format.kind, 'title': title},
    ),
  );

  Future<CatalogDownload> catalogDownload(String id) async =>
      readCatalogDownload(
        await _ask('/api/catalog-downloads/${Uri.encodeComponent(id)}'),
      );

  /// Saves a book on this device, without keeping it on the server.
  Future<void> saveCatalogBook(
    String id,
    CatalogFormat format,
    String title,
    File file,
    void Function(int received, int total) progress,
  ) => saveTo(
    '${_at(id)}/file${_query({'url': format.href, 'kind': format.kind, 'title': title})}',
    file,
    wait: _wait,
    progress: progress,
  );
}
