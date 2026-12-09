// Home and away addresses (backlog A1.3, PAR-3): the server on the LAN at home, and
// through Tailscale or a tunnel away. The app asks both for /healthz and uses the
// first to answer, as Monterrey Desktop does (desktop/core/src/server.rs).
import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// How often the address in use is checked again when nothing else prompts it.
const addressCheckEvery = Duration(minutes: 5);

/// The first of [addresses] whose [healthy] answers true, or null if none does.
/// All are asked at once, so a dead address costs nothing while another answers.
Future<Uri?> firstAnswering(
  List<Uri> addresses,
  Future<bool> Function(Uri) healthy,
) {
  if (addresses.isEmpty) return Future.value();
  final first = Completer<Uri?>();
  var left = addresses.length;
  for (final address in addresses) {
    healthy(address).catchError((Object _) => false).then((ok) {
      left--;
      if (first.isCompleted) return;
      if (ok) {
        first.complete(address);
      } else if (left == 0) {
        first.complete(null);
      }
    });
  }
  return first.future;
}

/// Whether [server] answers `GET /healthz` with "ok" within [timeout].
Future<bool> answersHealthz(
  Uri server, {
  Duration timeout = const Duration(seconds: 4),
}) async {
  final client = HttpClient()
    ..connectionTimeout = timeout
    ..findProxy = (_) => 'DIRECT';
  try {
    final request = await client
        .getUrl(server.resolve('/healthz'))
        .timeout(timeout);
    final response = await request.close().timeout(timeout);
    final body = await response.transform(utf8.decoder).join().timeout(timeout);
    return response.statusCode == 200 && body.trim() == 'ok';
  } catch (_) {
    return false;
  } finally {
    client.close(force: true);
  }
}

/// This device's network addresses, as one string that changes when the device
/// joins another network (Wi-Fi to mobile data, home to away). Sends nothing.
Future<String> networkSignature() async {
  try {
    final interfaces = await NetworkInterface.list();
    final addresses = [
      for (final interface in interfaces)
        for (final address in interface.addresses)
          if (!address.isLoopback && !address.isLinkLocal)
            '${interface.name}=${address.address}',
    ]..sort();
    return addresses.join(',');
  } catch (_) {
    return '';
  }
}
