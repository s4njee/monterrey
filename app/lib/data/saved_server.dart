import 'local_library.dart' show storageKey;
import 'models.dart';

/// An account on a server, as it's kept while another is in use (B12.5). Its
/// downloads, settings and unsent changes stay under its own key in the local
/// library.
class SavedServer {
  const SavedServer({
    required this.server,
    this.away,
    this.id,
    this.username,
    this.token,
    this.deviceId,
    this.deviceName,
    this.mayDownload = true,
  });

  factory SavedServer.fromJson(Json json) {
    final away = json['away'] as String?;
    return SavedServer(
      server: Uri.parse(json['server'] as String),
      away: away == null ? null : Uri.parse(away),
      id: json['id'] as int?,
      username: json['username'] as String?,
      token: json['token'] as String?,
      deviceId: json['deviceId'] as int?,
      deviceName: json['deviceName'] as String?,
      mayDownload: json['mayDownload'] != false,
    );
  }

  final Uri server;
  final Uri? away;
  final int? id;
  final String? username;

  /// Null once this device was signed out there: using it asks for the password.
  final String? token;
  final int? deviceId;
  final String? deviceName;

  /// Whether the account may keep copies of books, as last heard (B14.2).
  final bool mayDownload;

  /// The key its data is kept under.
  String get account => accountKey(server, id);

  /// The address without its scheme, as a person would type it.
  String get label => server.hasPort
      ? '${server.host}:${server.port}${_path(server)}'
      : '${server.host}${_path(server)}';

  SavedServer signedOut() =>
      SavedServer(server: server, away: away, id: id, username: username);

  Json toJson() => {
    'server': server.toString(),
    if (away != null) 'away': away.toString(),
    'id': ?id,
    'username': ?username,
    'token': ?token,
    'deviceId': ?deviceId,
    'deviceName': ?deviceName,
    if (!mayDownload) 'mayDownload': false,
  };

  static String _path(Uri uri) => uri.path == '/' ? '' : uri.path;
}

String accountKey(Uri? server, int? id) => storageKey('$server|$id');
