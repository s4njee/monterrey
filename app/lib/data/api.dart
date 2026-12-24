import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';

import '../build_info.dart';
import 'decades.dart';
import 'filters.dart';
import 'manga.dart';
import 'models.dart';
import 'personal.dart';
import 'reading_defaults.g.dart';
import 'series.dart';

/// The version of the server's API this app speaks (server/internal/httpapi.APIVersion).
const apiVersion = 1;

/// The status of an answer to an app that's too old for the server (B1.9).
const updateNeeded = 426;

/// The server's minimum password length (server/internal/auth.MinPasswordLen).
const minPasswordLength = 10;

class AppError implements Exception {
  const AppError(this.message, {this.status, this.unreachable = false});
  final String message;
  final int? status;
  final bool unreachable;
  @override
  String toString() => message;
}

Uri serverAddress(String input) {
  const invalid = AppError('Enter a server address such as 192.168.1.10:8080.');
  final value = input.trim();
  final explicit = value.contains('://');
  final uri = Uri.tryParse(explicit ? value : 'https://$value');
  if (uri == null ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.hasQuery ||
      uri.hasFragment ||
      (uri.path != '' && uri.path != '/') ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      (uri.hasPort && (uri.port < 1 || uri.port > 65535))) {
    throw invalid;
  }
  final local = _localHost(uri.host);
  if (uri.scheme == 'http' && !local) {
    throw const AppError('Use HTTPS for servers outside your local network.');
  }
  final scheme = !explicit && local ? 'http' : uri.scheme;
  return Uri(
    scheme: scheme,
    host: uri.host,
    port: uri.hasPort ? uri.port : null,
  );
}

/// Splits an invite link (B14.2) into the server's address, as it was written,
/// and the secret after the #; null when it isn't one. Shared cases:
/// design/invite-links.json.
({String address, String invite})? inviteLink(String link) {
  final match = RegExp(
    r'^((?:https?://)?[^/?#@\s]+)/join/?#([\w-]{43})$',
    caseSensitive: false,
  ).firstMatch(link.trim());
  return match == null ? null : (address: match[1]!, invite: match[2]!);
}

bool _localHost(String host) {
  final address = InternetAddress.tryParse(host);
  if (address == null) return host.endsWith('.local');
  // Loopback never leaves the device, so plain HTTP to it is safe.
  if (address.isLoopback) return true;
  final bytes = address.rawAddress;
  if (bytes.length == 4) {
    return bytes[0] == 10 ||
        (bytes[0] == 172 && bytes[1] >= 16 && bytes[1] <= 31) ||
        (bytes[0] == 192 && bytes[1] == 168) ||
        (bytes[0] == 100 && bytes[1] >= 64 && bytes[1] <= 127);
  }
  return (bytes[0] & 0xfe) == 0xfc ||
      (bytes[0] == 0xfe && (bytes[1] & 0xc0) == 0x80);
}

class MonterreyApi {
  MonterreyApi(
    this.server, {
    this.token,
    this.onUnauthorized,
    this.onUnreachable,
    HttpClientAdapter? adapter,
  }) : _http = Dio(
         BaseOptions(
           connectTimeout: const Duration(seconds: 5),
           receiveTimeout: const Duration(seconds: 12),
           followRedirects: false,
         ),
       ) {
    // Tests answer in the server's place.
    _http.httpClientAdapter =
        adapter ??
        IOHttpClientAdapter(
          createHttpClient: () => HttpClient()..findProxy = (_) => 'DIRECT',
        );
  }

  final Uri server;
  final String? token;
  final void Function()? onUnauthorized;

  /// Called when the server can't be reached, so the other address can be tried.
  final void Function()? onUnreachable;
  final Dio _http;

  Uri endpoint(String path) {
    final uri = server.resolve(path);
    if (uri.origin != server.origin || uri.userInfo.isNotEmpty) {
      throw const AppError('The server returned an invalid link.');
    }
    return uri;
  }

  Map<String, String> get headers => {
    // So a server this app is too old for can say so (426).
    'X-Monterrey-Client': 'app/$appVersion',
    if (token != null) 'Authorization': 'Bearer $token',
  };

  Future<T> _request<T>(
    String path, {
    String method = 'GET',
    Object? data,
    ResponseType? type,
  }) async {
    try {
      final response = await _http.requestUri<T>(
        endpoint(path),
        data: data,
        options: Options(method: method, headers: headers, responseType: type),
      );
      return response.data as T;
    } on DioException catch (error) {
      final status = error.response?.statusCode;
      if (status == 401 && token != null) onUnauthorized?.call();
      if (status == null) {
        if (_notHttps(error)) {
          throw const AppError(
            'That address doesn’t use HTTPS. Try it with http:// instead.',
          );
        }
        if (error.type == DioExceptionType.badCertificate ||
            error.error is HandshakeException) {
          throw const AppError(
            'The server’s HTTPS certificate isn’t trusted. A self-signed '
            'certificate won’t work: use an address with a trusted '
            'certificate, or the server’s http:// address on your home network.',
          );
        }
        onUnreachable?.call();
        throw AppError(unreachableMessage(error), unreachable: true);
      }
      final message = switch (status) {
        401 when token == null => 'Check your username and password.',
        401 => 'Your session expired. Sign in again.',
        404 => 'This item is no longer available on the server.',
        updateNeeded => switch (error.response?.data) {
          {'error': final String message} => message,
          _ => 'This app is too old for this server. Please update the app.',
        },
        429 => 'Too many sign-in attempts. Wait a minute and try again.',
        >= 300 && < 400 =>
          'Enter the server’s final address instead of a redirect.',
        _ => 'The server could not complete the request. Try again.',
      };
      throw AppError(message, status: status);
    } on TypeError {
      throw const AppError('The server returned an unexpected response.');
    }
  }

  /// Whether the server has no accounts yet, so every sign-in fails until
  /// someone creates the first one in a browser.
  Future<bool> needsSetup() async {
    try {
      return (await _request<Json>('/api/setup'))['needsSetup'] == true;
    } on AppError {
      return false;
    }
  }

  Future<void> check() async {
    try {
      final health = await _request<String>(
        '/healthz',
        type: ResponseType.plain,
      );
      if (health.trim() != 'ok') throw const AppError('wrong service');
      final info = await _request<Json>('/api/info');
      if (info['service'] != 'monterrey' ||
          info['version'] is! String ||
          (info['version'] as String).isEmpty) {
        throw const AppError('wrong service');
      }
      if (info['apiVersion'] case final version when version != apiVersion) {
        throw AppError(
          version is int && version > apiVersion
              ? 'This app is too old for this server. Please update the app.'
              : 'This server is too old for this app. Please update the server.',
          status: updateNeeded,
        );
      }
    } on AppError catch (error) {
      if (error.unreachable ||
          error.message.contains('HTTPS') ||
          error.status == updateNeeded) {
        rethrow;
      }
      throw const AppError(
        'This address did not respond as a Monterrey server.',
      );
    }
  }

  /// Signs in. An error with status [codeNeeded] asks for a [code] from an
  /// authenticator app, or a recovery code, as well (B14.3).
  Future<Json> login(
    String username,
    String password, {
    required String deviceName,
    String? code,
  }) async {
    try {
      return await _request<Json>(
        '/api/auth/login',
        method: 'POST',
        data: {
          'username': username,
          'password': password,
          'client': 'device',
          'deviceName': deviceName,
          'platform': Platform.operatingSystem,
          'code': ?code,
        },
      );
    } on AppError catch (error) {
      if (error.status != 403 || code == null) rethrow;
      throw const AppError(
        'That code isn’t right, or was used already. Try the next one.',
        status: 403,
      );
    }
  }

  static const codeNeeded = 428;

  /// What the server's single sign-on provider is called; empty when it has
  /// none, or is older than B14.3.
  Future<String> provider() async =>
      (await _request<Json>('/api/info'))['singleSignOn'] as String? ?? '';

  /// Trades the code a sign-in in the browser ended with, and the secret its
  /// challenge was made from, for a token. Why it failed is in the server's words.
  Future<Json> finishProviderSignIn(
    String code,
    String verifier, {
    required String deviceName,
  }) async {
    final reply = await answer(
      '/api/auth/oidc/finish',
      data: {
        'code': code,
        'verifier': verifier,
        'deviceName': deviceName,
        'platform': Platform.operatingSystem,
      },
    );
    if (reply.status == 200) return reply.data;
    throw AppError(
      reply.data['error'] as String? ??
          'The server could not complete the request. Try again.',
      status: reply.status,
    );
  }

  /// The signed-in user's sessions and devices, this one marked `current`.
  Future<List<Json>> devices() async =>
      (await _request<List<Object?>>('/api/me/devices')).cast<Json>();

  /// Renames a session or device (PR-3).
  Future<void> renameDevice(int id, String name) => _request<Object?>(
    '/api/me/devices/$id',
    method: 'PATCH',
    data: {'name': name},
  );

  /// Signs a session or device out, or revokes a catalog token.
  Future<void> signOutDevice(int id) =>
      _request<Object?>('/api/me/devices/$id', method: 'DELETE');

  /// Changes the signed-in user's password. The server then revokes every token,
  /// this one included, and answers with a new one, as [login] does. An older
  /// server doesn't: the caller signs in again with [next] when this is null.
  Future<Json?> changePassword(String current, String next) async {
    try {
      final reply = await _request<Object?>(
        '/api/me/password?stay',
        method: 'POST',
        data: {'current': current, 'new': next},
      );
      return reply is Json && reply['token'] is String ? reply : null;
    } on AppError catch (error) {
      throw switch (error.status) {
        403 => const AppError('Your current password is wrong.', status: 403),
        400 => const AppError(
          'The new password must be at least $minPasswordLength characters.',
          status: 400,
        ),
        429 => const AppError(
          'Too many attempts. Wait a minute and try again.',
          status: 429,
        ),
        _ => error,
      };
    }
  }

  Future<void> logout() async {
    await _request<Object?>('/api/auth/logout', method: 'POST');
  }

  /// The signed-in user, with what they may do (B14.2).
  Future<Json> me() async => (await _request<Json>('/api/me'))['user'] as Json;

  /// Whether the signed-in user may add books. Older servers only let
  /// administrators, and don't say.
  Future<bool> mayUpload() async {
    final user = await me();
    return (user['canUpload'] ?? user['isAdmin']) == true;
  }

  /// Asks whose invite this is, or with a [password], accepts it and signs in
  /// (B14.2). Refusals are in the server's words: a name that's taken, an
  /// invite that has expired.
  Future<Json> join(
    String invite, {
    String? username,
    String? password,
    String? deviceName,
  }) async {
    final reply = await answer(
      '/api/auth/join',
      data: {
        'invite': invite,
        'username': ?username,
        'password': ?password,
        'client': 'device',
        'deviceName': ?deviceName,
        'platform': Platform.operatingSystem,
      },
    );
    if (reply.status == 200) return reply.data;
    final said = reply.data['error'];
    throw AppError(switch (reply.status) {
      // An address that isn't a server knows nothing of invites.
      404 when said is! String || !said.contains('invite') =>
        'That address isn’t a Monterrey server, or it’s too old for invites.',
      429 => 'Too many attempts. Wait a minute and try again.',
      _ when said is String => said,
      _ => 'The server could not complete the request. Try again.',
    }, status: reply.status);
  }

  /// Asks for [path] and gives back whatever is answered, a refusal too, for a
  /// caller that has use for its details (B11.3). Not being answered throws.
  Future<({int status, Json data})> answer(
    String path, {
    String method = 'POST',
    Object? data,
    Map<String, String> headers = const {},
    void Function(int)? sent,
    CancelToken? cancel,
    Duration wait = const Duration(seconds: 45),
  }) async {
    try {
      final response = await _http.requestUri<Object?>(
        endpoint(path),
        data: data,
        cancelToken: cancel,
        onSendProgress: sent == null ? null : (count, _) => sent(count),
        options: Options(
          method: method,
          headers: {...this.headers, ...headers},
          validateStatus: (_) => true,
          sendTimeout: data == null ? null : const Duration(minutes: 5),
          receiveTimeout: wait,
        ),
      );
      if (response.statusCode == 401) onUnauthorized?.call();
      final body = response.data;
      return (
        status: response.statusCode ?? 0,
        data: body is Json ? body : const <String, dynamic>{},
      );
    } on DioException catch (error) {
      if (error.type == DioExceptionType.cancel) rethrow;
      onUnreachable?.call();
      throw AppError(unreachableMessage(error), unreachable: true);
    }
  }

  /// Private shelves (B14.10): whether they're on and unlocked here, and what is
  /// in them. Refusals are in the server's words.
  Future<Json> private(String method, [String path = '', Json? data]) async {
    final reply = await answer(
      '/api/me/private$path',
      method: method,
      data: data,
      wait: const Duration(seconds: 12),
    );
    if (reply.status == 200) return reply.data;
    throw AppError(switch (reply.status) {
      401 => 'Your session expired. Sign in again.',
      404 || 405 => 'This server is too old for private shelves.',
      429 => 'Too many attempts. Wait a while and try again.',
      _ =>
        reply.data['error'] as String? ??
            'The server could not complete the request. Try again.',
    }, status: reply.status);
  }

  Future<Json> home() => _request<Json>('/api/home');

  /// The libraries the signed-in user can see, with their book counts.
  Future<List<LibrarySummary>> libraries() async =>
      (await _request<List<Object?>>('/api/libraries'))
          .cast<Json>()
          .map(LibrarySummary.fromJson)
          .toList();

  Future<Json> books({
    String? status,
    String sort = 'recent',
    String? query,
    String? cursor,
    int? library,
    String decade = '',
    int? year,
    BookFilters filters = const BookFilters(),
  }) => _request<Json>(
    _listing(
      '/api/books',
      status: status,
      sort: sort,
      query: query,
      cursor: cursor,
      library: library,
      decade: decade,
      year: year,
      filters: filters,
    ),
  );

  /// The series of the books a listing would show (B10.1).
  Future<Json> series({
    String? status,
    String sort = 'recent',
    String? query,
    String? cursor,
    int? library,
    String decade = '',
    int? year,
    BookFilters filters = const BookFilters(),
  }) => _request<Json>(
    _listing(
      '/api/series',
      status: status,
      sort: sort,
      query: query,
      cursor: cursor,
      library: library,
      decade: decade,
      year: year,
      filters: filters,
    ),
  );

  String _listing(
    String path, {
    String? status,
    required String sort,
    String? query,
    String? cursor,
    int? library,
    required String decade,
    int? year,
    required BookFilters filters,
  }) => Uri(
    path: path,
    queryParameters: {
      'sort': sort,
      // Comics by decade run to thousands: more at a time keeps ahead of a
      // fast scroll.
      'limit': decade.isEmpty ? '36' : '120',
      'status': ?status,
      if (library != null) 'library': '$library',
      if (query != null && query.isNotEmpty) ...{'q': query, 'text': '1'},
      if (cursor != null && cursor.isNotEmpty) 'cursor': cursor,
      if (decade.isNotEmpty) 'decade': decade,
      if (year != null) 'year': '$year',
      ...filters.query,
    },
  ).toString();

  String _seriesPath(String id) => '/api/series/${Uri.encodeComponent(id)}';
  Future<SeriesDetail> seriesDetail(String id) async =>
      SeriesDetail(await _request<Json>(_seriesPath(id)));

  /// Marks all of a series: 'finished', 'want', or '' for not read.
  Future<SeriesDetail> markSeries(String id, String status) async =>
      SeriesDetail(
        await _request<Json>(
          '${_seriesPath(id)}/state',
          method: 'PUT',
          data: {'status': status},
        ),
      );

  /// What to read after a book (B10.2), in [order]: the query of the listing it
  /// was opened from, or '' for its series.
  Future<Book?> next(String id, [String order = '']) async =>
      switch ((await _request<Json>(
        '${bookPath(id)}/next${order.isEmpty ? '' : '?$order'}',
      ))['next']) {
        final Json book => Book(book),
        _ => null,
      };

  /// The home page's shelves (B10.3).
  Future<List<HomeShelf>> homeShelves() async => [
    for (final shelf
        in ((await _request<Json>('/api/home/shelves'))['shelves'] as List)
            .cast<Json>())
      HomeShelf(shelf),
  ];

  /// Names in [role] with how many books each has (B10.5).
  Future<({List<(String, int)> names, int total})> browse(
    String role, {
    String find = '',
    int limit = 200,
  }) async {
    final result = await _request<Json>(
      Uri(
        path: '/api/browse/$role',
        queryParameters: {'limit': '$limit', if (find.isNotEmpty) 'find': find},
      ).toString(),
    );
    return (
      names: [
        for (final item in (result['items'] as List).cast<Json>())
          (item['name'] as String, item['books'] as int),
      ],
      total: result['total'] as int,
    );
  }

  /// What the reader keeps in their account: saved filters, the order of
  /// shelves and collections, goals, a book's reading settings. [value] null deletes one.
  Future<List<Json>> items(String kind, {bool deleted = false}) async =>
      (await _request<List<Object?>>(
        '/api/me/items?kind=$kind${deleted ? '&deleted=1' : ''}',
      )).cast<Json>();
  Future<void> putItem(String kind, String id, Json? value, {int? at}) =>
      _request<Object?>(
        '/api/me/items/$kind/${Uri.encodeComponent(id)}',
        method: 'PUT',
        data: {
          if (value == null) 'deleted': true else 'value': value,
          'updatedAt': at ?? DateTime.now().millisecondsSinceEpoch,
        },
      );

  Future<ReadingStats> stats(int year, String zone) async => ReadingStats(
    await _request<Json>(
      Uri(
        path: '/api/me/stats',
        queryParameters: {'year': '$year', 'zone': zone},
      ).toString(),
    ),
  );

  /// The statistics as CSV: 'days' or 'finished'.
  Future<Uint8List> statsExport(String what, String zone) => bytes(
    Uri(
      path: '/api/me/stats/export',
      queryParameters: {'of': what, 'zone': zone},
    ).toString(),
  );

  // Reading lists (B10.6).
  String _listPath(String id) => '/api/lists/${Uri.encodeComponent(id)}';
  Future<List<ReadingList>> lists() async => [
    for (final list in (await _request<List<Object?>>(
      '/api/lists',
    )).cast<Json>())
      ReadingList(list),
  ];
  Future<ReadingList> list(String id) async =>
      ReadingList(await _request<Json>(_listPath(id)));
  Future<ReadingList> createList(String name, List<ListEntry> entries) async =>
      ReadingList(
        await _request<Json>(
          '/api/lists',
          method: 'POST',
          data: {
            'name': name,
            'entries': [for (final entry in entries) entry.value],
          },
        ),
      );

  /// Changes a list's name, description, sharing (an admin's) or entries.
  Future<ReadingList> updateList(String id, Json change) async => ReadingList(
    await _request<Json>(_listPath(id), method: 'PATCH', data: change),
  );
  Future<void> deleteList(String id) =>
      _request<Object?>(_listPath(id), method: 'DELETE');

  /// Renames a collection; one of that name already takes its books.
  Future<void> renameCollection(String name, String to) => _request<Object?>(
    '/api/collections/${Uri.encodeComponent(name)}',
    method: 'PATCH',
    data: {'name': to},
  );
  Future<void> deleteCollection(String name) => _request<Object?>(
    '/api/collections/${Uri.encodeComponent(name)}',
    method: 'DELETE',
  );

  /// The Manga page (B9.6). Choosing a country or following answers with the page.
  Future<MangaListing> manga() async =>
      MangaListing.fromJson(await _request<Json>('/api/manga'));

  Future<MangaListing> setMangaCountry(String country) async =>
      MangaListing.fromJson(
        await _request<Json>(
          '/api/manga/country',
          method: 'POST',
          data: {'country': country},
        ),
      );

  Future<MangaListing> followManga(int id, bool follow) async =>
      MangaListing.fromJson(
        await _request<Json>(
          '/api/manga/follow',
          method: 'POST',
          data: {'id': id, 'follow': follow},
        ),
      );

  Future<FreeListing> freeComics() async =>
      FreeListing.fromJson(await _request<Json>('/api/comics'));

  /// Following again marks a series' issues so far as seen.
  Future<FreeListing> followComics(String id, bool follow) async =>
      FreeListing.fromJson(
        await _request<Json>(
          '/api/comics/follow',
          method: 'POST',
          data: {'id': id, 'follow': follow},
        ),
      );

  /// Starts a download into the server's Uploads; [freeComics] shows how it goes.
  Future<void> downloadComic(String id) => _request<Object?>(
    '/api/comics/download',
    method: 'POST',
    data: {'id': id},
  );

  /// How many comics [books] would list from each decade (B9.2).
  Future<Decades> decades({
    String? status,
    String? query,
    int? library,
    BookFilters filters = const BookFilters(),
  }) async {
    final parameters = {
      'status': ?status,
      if (library != null) 'library': '$library',
      if (query != null && query.isNotEmpty) ...{'q': query, 'text': '1'},
      ...filters.query,
    };
    return Decades.fromJson(
      await _request<Json>(
        Uri(
          path: '/api/books/decades',
          queryParameters: parameters.isEmpty ? null : parameters,
        ).toString(),
      ),
    );
  }

  /// Finds [query] in one book. For a PDF, one result per page from the
  /// server's text index, and `searchable` false for a scan (PR-4).
  Future<Json> searchBook(String id, String query, {int limit = 500}) =>
      _request<Json>(
        Uri(
          path: '/api/books/$id/search',
          queryParameters: {'q': query, 'limit': '$limit'},
        ).toString(),
      );

  /// One page of a PDF as text: `text`, and `source` (file, recognised or
  /// none) (B6.7, B6.8).
  Future<Json> pageText(String id, int page) =>
      _request<Json>('/api/books/$id/text/$page');

  /// Books in [series] (the server's search matches series names), in series
  /// order. A few pages at most: enough for "Download next 3 in series".
  Future<List<Book>> seriesBooks(String series) async {
    final books = <Book>[];
    String? cursor;
    for (var page = 0; page < 5; page++) {
      final response = await _request<Json>(
        Uri(
          path: '/api/books',
          queryParameters: {
            'q': series,
            'sort': 'grouped',
            'limit': '200',
            'cursor': ?cursor,
          },
        ).toString(),
      );
      books.addAll(
        (response['items'] as List? ?? []).cast<Json>().map(Book.new),
      );
      cursor = response['nextCursor'] as String?;
      if (cursor == null || cursor.isEmpty) break;
    }
    return books;
  }

  String bookPath(String id) => '/api/books/${Uri.encodeComponent(id)}';
  Future<Book> detail(String id) async =>
      Book(await _request<Json>(bookPath(id)));
  Future<Json> pages(String id) => _request<Json>('${bookPath(id)}/pages');
  Future<Json> positions(String id) =>
      _request<Json>('${bookPath(id)}/pub/~readium/positions.json');
  Future<Json> updateState(String id, Json data) =>
      _request<Json>('${bookPath(id)}/state', method: 'PUT', data: data);

  /// Changes after [since], with bookmarks and page notes (PR-8), kept words
  /// (B4.7), and ratings and the dates books were read (B10.8).
  Future<Json> syncChanges(int since) =>
      _request<Json>('/api/sync?since=$since&marks=1&words=1&diary=1');

  /// The reader's rating and private review of a book.
  Future<void> updateReview(String id, Json data) =>
      _request<Object?>('${bookPath(id)}/review', method: 'PUT', data: data);

  /// One time the book was read.
  Future<void> updateReading(String id, String reading, Json data) =>
      _request<Object?>(
        '${bookPath(id)}/readings/${Uri.encodeComponent(reading)}',
        method: 'PUT',
        data: data,
      );

  /// Time spent reading a book on a day.
  Future<void> updateSession(String id, String session, Json data) =>
      _request<Object?>(
        '${bookPath(id)}/sessions/${Uri.encodeComponent(session)}',
        method: 'PUT',
        data: data,
      );

  /// Keeps or deletes a looked-up word.
  Future<Json> updateWord(String id, String word, Json data) => _request<Json>(
    '${bookPath(id)}/words/${Uri.encodeComponent(word)}',
    method: 'PUT',
    data: data,
  );

  /// The dictionaries an admin added for everyone (B4.6).
  Future<Json> dictionaries() => _request<Json>('/api/dictionaries');

  /// Saves a file from the server as it arrives, however large.
  Future<void> saveTo(
    String path,
    File file, {
    Duration? wait,
    void Function(int received, int total)? progress,
  }) async {
    await _http.downloadUri(
      endpoint(path),
      file.path,
      onReceiveProgress: progress,
      options: Options(headers: headers, receiveTimeout: wait),
    );
  }

  /// Saves or deletes a bookmark or page note.
  Future<Json> updateMark(String id, String mark, Json data) => _request<Json>(
    '${bookPath(id)}/marks/${Uri.encodeComponent(mark)}',
    method: 'PUT',
    data: data,
  );

  Future<Json> progress(String id) =>
      _request<Json>('${bookPath(id)}/progress');

  /// Where KOReader was in this book's file (B12.2), or null.
  Future<Json?> koreaderPlace(String id) async =>
      (await _request<Json>('${bookPath(id)}/koreader'))['place'] as Json?;

  /// The address books are sent `from`, empty when sending isn't set up, and
  /// the reader's Kindle's own `address` (B12.3).
  Future<Json> kindle() => _request<Json>('/api/me/kindle');

  Future<Json> setKindle(String address) => _request<Json>(
    '/api/me/kindle',
    method: 'PUT',
    data: {'address': address},
  );

  /// The reader's AniList account and the series sent there (B12.8). They
  /// connect it on the web.
  Future<Json> tracker() => _request<Json>('/api/me/tracker');

  Future<List<Json>> searchTracker(String name) async =>
      (await _request<List<dynamic>>(
        '/api/me/tracker/search?q=${Uri.encodeQueryComponent(name)}',
      )).cast<Json>();

  /// Sends a series' finished volumes to the manga [media], or stops with null.
  Future<Json> trackSeries(String id, int? media) => _request<Json>(
    '${_seriesPath(id)}/tracker',
    method: media == null ? 'DELETE' : 'PUT',
    data: media == null ? null : {'mediaId': media},
  );

  /// Has the server email the book. True while it's still being sent.
  Future<bool> sendToKindle(String id) async {
    final reply = await answer('${bookPath(id)}/kindle');
    if (reply.status >= 200 && reply.status < 300) return reply.status == 202;
    throw AppError(
      reply.data['error'] as String? ?? 'This book could not be sent.',
      status: reply.status,
    );
  }

  Future<Json> updateProgress(String id, Json data) =>
      _request<Json>('${bookPath(id)}/progress', method: 'PUT', data: data);

  Future<Json> updateHighlight(String id, String highlight, Json data) =>
      _request<Json>(
        '${bookPath(id)}/highlights/${Uri.encodeComponent(highlight)}',
        method: 'PUT',
        data: data,
      );

  Future<Json> updateCollection(String id, Json data) =>
      _request<Json>('${bookPath(id)}/collection', method: 'PUT', data: data);

  /// The reading settings the user chose, shared by their devices:
  /// `{settings, version, updatedAt}` (format v2: chosen values only).
  Future<Json> readingSettings() => _request<Json>('/api/me/settings');

  /// Fonts an admin uploaded for everyone (B3.9).
  Future<Json> fonts() => _request<Json>('/api/fonts');

  /// Saves every value the reader chose; anything left out follows the default.
  Future<Json> saveReadingSettings(Json settings, int updatedAt) =>
      _request<Json>(
        '/api/me/settings',
        method: 'PUT',
        data: {
          'settings': settings,
          'version': ReadingDefaults.version,
          'updatedAt': updatedAt,
        },
      );

  /// Sends page-dwell samples; returns `{wordsPerMinute, samples, accepted}`.
  Future<Json> readingSpeed(List<Json> samples) => _request<Json>(
    '/api/me/reading-speed',
    method: 'POST',
    data: {'samples': samples},
  );

  Future<Uint8List> bytes(String path) async => Uint8List.fromList(
    await _request<List<int>>(path, type: ResponseType.bytes),
  );

  void close() => _http.close();
}

/// Whether a TLS handshake failed because the address answers plain HTTP.
bool _notHttps(DioException error) {
  final cause = error.error;
  return cause is HandshakeException &&
      '$cause'.toUpperCase().contains('WRONG_VERSION_NUMBER');
}

/// What to try when the server can't be reached (backlog-v1.md L7.1).
String unreachableMessage(DioException error) {
  final cause = error.error;
  if (error.type == DioExceptionType.connectionTimeout ||
      error.type == DioExceptionType.receiveTimeout) {
    return 'The server didn’t answer in time. Check that it is running and '
        'that this device is on its network.';
  }
  if (cause is SocketException) {
    final code = cause.osError?.errorCode;
    final said = '${cause.message} ${cause.osError?.message}';
    if (said.contains('Failed host lookup') || said.contains('nodename')) {
      return 'That server name wasn’t found. Check the address for typing '
          'mistakes.';
    }
    if (code == 111 || code == 61 || said.contains('refused')) {
      return 'Nothing answered at that address. Check the port number, and '
          'that the server is running.';
    }
  }
  return 'Could not reach the server. Check your connection and try again.';
}
