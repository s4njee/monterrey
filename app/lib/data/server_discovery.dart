import 'dart:async';
import 'dart:io';

import 'package:bonsoir/bonsoir.dart';

import 'api.dart';

/// DNS-SD service type the server advertises (server/internal/discovery).
const monterreyService = '_monterrey._tcp';

/// A Monterrey server found on the local network.
class DiscoveredServer {
  const DiscoveredServer({
    required this.name,
    required this.address,
    this.version,
  });

  /// The server's name (MONTERREY_NAME), e.g. "Monterrey on attic".
  final String name;

  /// Where to connect, already validated by [serverAddress].
  final Uri address;
  final String? version;

  /// The address as shown to people: host and port, without the scheme.
  String get label {
    final host = address.host.contains(':')
        ? '[${address.host}]'
        : address.host;
    return address.hasPort ? '$host:${address.port}' : host;
  }

  @override
  bool operator ==(Object other) =>
      other is DiscoveredServer &&
      other.name == name &&
      other.address == address &&
      other.version == version;

  @override
  int get hashCode => Object.hash(name, address, version);
}

/// Picks the address to connect to for a resolved service.
///
/// A public URL advertised in the TXT record (`url=`, set by MONTERREY_PUBLIC_URL)
/// wins, so TLS setups keep using their certificate. Otherwise an IPv4 address,
/// then a routable IPv6 one, then the `.local` host name. Link-local IPv6 is
/// skipped: it needs an interface zone that URLs can't carry reliably.
Uri? discoveredAddress({
  required List<String> addresses,
  String? hostname,
  required int port,
  Map<String, String> attributes = const {},
}) {
  final public = attributes['url'];
  if (public != null && public.isNotEmpty) {
    try {
      return serverAddress(public);
    } on AppError {
      // Fall through to the LAN address.
    }
  }
  if (port < 1 || port > 65535) return null;
  final parsed = [
    for (final a in addresses) ?InternetAddress.tryParse(a.split('%').first),
  ];
  final ipv4 = parsed.where((a) => a.type == InternetAddressType.IPv4);
  final ipv6 = parsed.where(
    (a) => a.type == InternetAddressType.IPv6 && !a.isLinkLocal,
  );
  final candidates = [
    for (final a in [...ipv4, ...ipv6])
      Uri(scheme: 'http', host: a.address, port: port),
    if (hostname != null && hostname.isNotEmpty)
      Uri(
        scheme: 'http',
        host: hostname.endsWith('.')
            ? hostname.substring(0, hostname.length - 1)
            : hostname,
        port: port,
      ),
  ];
  for (final uri in candidates) {
    try {
      // Same rules as typed addresses: plain http only for private networks.
      return serverAddress(uri.toString());
    } on AppError {
      continue;
    }
  }
  return null;
}

/// Lists Monterrey servers on the local network while listened to.
abstract class ServerDiscovery {
  /// The servers currently visible, sorted by name. A new list on every change;
  /// the stream errors if the platform can't browse.
  Stream<List<DiscoveredServer>> servers();
}

/// [ServerDiscovery] over the platform's mDNS stack (Bonjour on iOS, NSD on Android).
class BonsoirServerDiscovery implements ServerDiscovery {
  @override
  Stream<List<DiscoveredServer>> servers() {
    final found = <String, DiscoveredServer>{};
    BonsoirDiscovery? discovery;
    StreamSubscription<BonsoirDiscoveryEvent>? events;
    late final StreamController<List<DiscoveredServer>> out;

    void publish() {
      final list = found.values.toList()
        ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      if (!out.isClosed) out.add(list);
    }

    void onEvent(BonsoirDiscoveryEvent event) {
      switch (event) {
        case BonsoirDiscoveryServiceFoundEvent():
          event.service.resolve(discovery!.serviceResolver);
        case BonsoirDiscoveryServiceResolvedEvent():
        case BonsoirDiscoveryServiceUpdatedEvent():
          final service = event.service!;
          final address = discoveredAddress(
            addresses: service.hostAddresses,
            hostname: service.hostname,
            port: service.port,
            attributes: service.attributes,
          );
          if (address == null) return;
          found[service.name] = DiscoveredServer(
            name: service.name,
            address: address,
            version: service.attributes['version'],
          );
          publish();
        case BonsoirDiscoveryServiceLostEvent():
          if (found.remove(event.service.name) != null) publish();
        default:
          break;
      }
    }

    Future<void> start() async {
      try {
        final d = discovery = BonsoirDiscovery(
          type: monterreyService,
          printLogs: false,
        );
        await d.initialize();
        if (out.isClosed) return;
        events = d.eventStream?.listen(onEvent);
        await d.start();
        publish(); // an empty list: browsing has started
      } catch (error, stack) {
        if (!out.isClosed) out.addError(error, stack);
      }
    }

    out = StreamController<List<DiscoveredServer>>(
      onListen: start,
      onCancel: () async {
        await events?.cancel();
        final d = discovery;
        if (d != null && d.isReady && !d.isStopped) await d.stop();
      },
    );
    return out.stream;
  }
}
