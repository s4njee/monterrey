import 'package:material_ui/material_ui.dart';

import '../data/saved_server.dart';
import '../data/session.dart';
import '../ui/paper_widgets.dart';
import 'common.dart';

/// The servers this device is signed in to (B12.5). One is in use at a time, and
/// each keeps its own downloads and unsent changes.
class ServersPage extends StatefulWidget {
  const ServersPage({super.key, required this.session});
  final Session session;

  @override
  State<ServersPage> createState() => _ServersPageState();
}

class _ServersPageState extends State<ServersPage> {
  bool _busy = false;
  String? _error;

  /// Runs [change], which puts another page under this one, and closes this one.
  Future<void> _leave(Future<void> Function() change) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final navigator = Navigator.of(context);
    try {
      await change();
      if (mounted) navigator.popUntil((route) => route.isFirst);
    } catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = errorMessage(error, 'Could not use that server. Try again.');
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final session = widget.session;
    return Scaffold(
      appBar: AppBar(title: const Text('Servers')),
      body: ListView(
        padding: EdgeInsets.symmetric(
          horizontal: pageGutter(context),
          vertical: 12,
        ),
        children: [
          if (session.current case final current?)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.check),
              title: Text(current.label),
              subtitle: Text('${current.username ?? ''} · in use'),
            ),
          for (final other in session.others)
            ServerTile(
              session: session,
              server: other,
              onTap: _busy ? null : () => _leave(() => session.switchTo(other)),
            ),
          const SizedBox(height: 12),
          if (_error case final error?) InlineError(message: error),
          const Text(
            'Cafe shows one server’s library at a time. Each keeps its own '
            'downloads, and reading that hasn’t been sent yet.',
          ),
          const SizedBox(height: 16),
          Align(
            alignment: Alignment.centerLeft,
            child: PillButton.secondary(
              label: 'Add a server',
              onPressed: _busy ? null : () => _leave(session.addServer),
            ),
          ),
        ],
      ),
    );
  }
}

/// A server signed in to but not in use, with what it still has to be sent.
class ServerTile extends StatefulWidget {
  const ServerTile({
    super.key,
    required this.session,
    required this.server,
    required this.onTap,
  });

  final Session session;
  final SavedServer server;
  final VoidCallback? onTap;

  @override
  State<ServerTile> createState() => _ServerTileState();
}

class _ServerTileState extends State<ServerTile> {
  late final _pending = widget.session.pendingFor(widget.server);

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: _pending,
    builder: (context, snapshot) {
      final pending = snapshot.data ?? 0;
      return ListTile(
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.dns_outlined),
        title: Text(widget.server.label),
        subtitle: Text(
          [
            ?widget.server.username,
            if (widget.server.token == null) 'signed out',
            if (pending > 0) '$pending waiting to sync',
          ].join(' · '),
        ),
        trailing: const Icon(Icons.chevron_right),
        onTap: widget.onTap,
      );
    },
  );
}
