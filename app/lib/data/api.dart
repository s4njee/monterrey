import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';

import 'models.dart';
import 'reading_defaults.g.dart';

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
  }) : _http = Dio(
         BaseOptions(
           connectTimeout: const Duration(seconds: 5),
           receiveTimeout: const Duration(seconds: 12),
           followRedirects: false,
         ),
       ) {
    _http.httpClientAdapter = IOHttpClientAdapter(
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
    if (token != null) 'Authorization': 'Bearer $token',
  };

  Future<T> _request<T>(
    String path, {
    String method = 'GET',
    Json? data,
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
      if (info['apiVersion'] != 1) {
        throw const AppError('This app requires Monterrey API version 1.');
      }
    } on AppError catch (error) {
      if (error.unreachable ||
          error.message.contains('HTTPS') ||
          error.message.contains('version')) {
        rethrow;
      }
      throw const AppError(
        'This address did not respond as a Monterrey server.',
      );
    }
  }

  Future<Json> login(
    String username,
    String password, {
    required String deviceName,
  }) => _request<Json>(
    '/api/auth/login',
    method: 'POST',
    data: {
      'username': username,
      'password': password,
      'client': 'device',
      'deviceName': deviceName,
      'platform': Platform.operatingSystem,
    },
  );

  /// The signed-in user's sessions and devices, this one marked `current`.
  Future<List<Json>> devices() async =>
      (await _request<List<Object?>>('/api/me/devices')).cast<Json>();

  /// Renames a session or device (PR-3).
  Future<void> renameDevice(int id, String name) => _request<Object?>(
    '/api/me/devices/$id',
    method: 'PATCH',
    data: {'name': name},
  );

  /// Changes the signed-in user's password. The server then revokes every token,
  /// this one included, so the caller signs in again with [next].
  Future<void> changePassword(String current, String next) async {
    try {
      await _request<Object?>(
        '/api/me/password',
        method: 'POST',
        data: {'current': current, 'new': next},
      );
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

  Future<Json> home() => _request<Json>('/api/home');

  Future<Json> books({
    String? status,
    String sort = 'recent',
    String? query,
    String? cursor,
  }) => _request<Json>(
    Uri(
      path: '/api/books',
      queryParameters: {
        'sort': sort,
        'limit': '36',
        'status': ?status,
        if (query != null && query.isNotEmpty) ...{'q': query, 'text': '1'},
        if (cursor != null && cursor.isNotEmpty) 'cursor': cursor,
      },
    ).toString(),
  );

  /// Finds [query] in one book. For a PDF, one result per page from the
  /// server's text index, and `searchable` false for a scan (PR-4).
  Future<Json> searchBook(String id, String query, {int limit = 500}) =>
      _request<Json>(
        Uri(
          path: '/api/books/$id/search',
          queryParameters: {'q': query, 'limit': '$limit'},
        ).toString(),
      );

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

  /// Changes after [since], with bookmarks and page notes (PR-8).
  Future<Json> syncChanges(int since) =>
      _request<Json>('/api/sync?since=$since&marks=1');

  /// Saves or deletes a bookmark or page note.
  Future<Json> updateMark(String id, String mark, Json data) => _request<Json>(
    '${bookPath(id)}/marks/${Uri.encodeComponent(mark)}',
    method: 'PUT',
    data: data,
  );

  Future<Json> progress(String id) =>
      _request<Json>('${bookPath(id)}/progress');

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
