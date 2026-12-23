import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../data/api.dart';
import '../data/device_library.dart';
import '../data/saved_server.dart';
import '../data/server_discovery.dart';
import '../data/session.dart';
import '../theme/paper_theme.dart';
import '../ui/paper_widgets.dart';
import 'common.dart';
import 'device_shelf.dart';
import 'join_page.dart';
import 'open_books.dart';
import 'servers_page.dart';

class ConnectPage extends StatefulWidget {
  const ConnectPage({
    super.key,
    required this.session,
    this.signIn = false,
    this.discovery,
    this.device,
  });
  final Session session;
  final bool signIn;

  /// Finds servers on the local network; defaults to the platform's mDNS.
  final ServerDiscovery? discovery;

  /// Books can be opened here without a server (B11.3).
  final DeviceLibrary? device;

  @override
  State<ConnectPage> createState() => _ConnectPageState();
}

class _ConnectPageState extends State<ConnectPage> {
  late final _address = TextEditingController(
    text: widget.session.server?.toString(),
  );
  late final _away = TextEditingController(
    text: widget.session.away?.toString(),
  );
  late final _username = TextEditingController(text: widget.session.username);
  final _password = TextEditingController();
  final _code = TextEditingController();

  /// The server asked for a code from an authenticator app too (B14.3).
  bool _asksCode = false;

  /// The server's single sign-on provider, such as Authentik, or empty.
  String _provider = '';
  bool _busy = false;
  bool _obscure = true;
  late String? _error = widget.signIn ? widget.session.signedOutReason : null;

  StreamSubscription<List<DiscoveredServer>>? _discovering;
  List<DiscoveredServer> _found = const [];
  bool _searching = true; // turns false after a while with nothing found
  bool _discoveryFailed = false;
  Timer? _searchTimeout;

  @override
  void initState() {
    super.initState();
    if (widget.signIn) {
      unawaited(
        widget.session.provider().then((name) {
          if (mounted) setState(() => _provider = name);
        }, onError: (Object _) {}),
      );
      return;
    }
    _discovering = (widget.discovery ?? BonsoirServerDiscovery())
        .servers()
        .listen(
          (servers) {
            if (mounted) setState(() => _found = servers);
          },
          onError: (Object _) {
            if (mounted) setState(() => _discoveryFailed = true);
          },
        );
    _searchTimeout = Timer(const Duration(seconds: 6), () {
      if (mounted) setState(() => _searching = false);
    });
  }

  @override
  void dispose() {
    _searchTimeout?.cancel();
    _discovering?.cancel();
    _address.dispose();
    _away.dispose();
    _username.dispose();
    _password.dispose();
    _code.dispose();
    super.dispose();
  }

  Future<void> _connectTo(DiscoveredServer server) {
    _address.text = server.label;
    return _submit(address: server.address.toString());
  }

  Future<void> _submit({String? address}) async {
    if (_busy) return;
    if (widget.signIn &&
        (_username.text.trim().isEmpty || _password.text.isEmpty)) {
      setState(() => _error = 'Enter your username and password.');
      return;
    }
    setState(() {
      _error = null;
      _busy = true;
    });
    try {
      if (widget.signIn) {
        await widget.session.signIn(
          _username.text,
          _password.text,
          code: _asksCode ? _code.text : null,
        );
      } else {
        await widget.session.connect(
          address ?? _address.text,
          awayInput: _away.text,
        );
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _code.clear();
          if (error is AppError && error.status == MonterreyApi.codeNeeded) {
            _asksCode = true;
          } else {
            _error = errorMessage(error, 'Could not continue. Try again.');
          }
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _useProvider() async {
    setState(() {
      _error = null;
      _busy = true;
    });
    try {
      await widget.session.signInWithProvider();
    } catch (error) {
      if (mounted) {
        setState(
          () => _error = errorMessage(error, 'Could not continue. Try again.'),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _switchTo(SavedServer other) async {
    setState(() => _busy = true);
    try {
      await widget.session.switchTo(other);
    } catch (error) {
      if (mounted) {
        setState(
          () => _error = errorMessage(error, 'Could not use that server.'),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final signIn = widget.signIn;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 400),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Eyebrow('Cafe', color: context.colors.accent),
                  const SizedBox(height: 10),
                  Text(
                    signIn ? 'Sign in' : 'Connect to your library',
                    style: Theme.of(context).textTheme.displayLarge,
                  ),
                  const SizedBox(height: 12),
                  Text(
                    signIn ? widget.session.server.toString() : 'Choose a server on this network, or enter its address.',
                  ),
                  const SizedBox(height: 24),
                  if (!signIn && !_discoveryFailed) ...[
                    _NearbyServers(
                      servers: _found,
                      searching: _searching,
                      onSelect: _busy ? null : _connectTo,
                    ),
                    const SizedBox(height: 24),
                  ],
                  if (_asksCode) ...[
                    TextField(
                      key: const ValueKey('code'),
                      controller: _code,
                      enabled: !_busy,
                      autofocus: true,
                      decoration: const InputDecoration(
                        labelText: 'Code',
                        helperText:
                            'From your authenticator app, or a recovery code.',
                        helperMaxLines: 2,
                      ),
                      autofillHints: const [AutofillHints.oneTimeCode],
                      autocorrect: false,
                      enableSuggestions: false,
                      onSubmitted: (_) => _submit(),
                    ),
                  ] else if (signIn) ...[
                    TextField(
                      controller: _username,
                      enabled: !_busy,
                      decoration: const InputDecoration(labelText: 'Username'),
                      autofillHints: const [AutofillHints.username],
                      textInputAction: TextInputAction.next,
                      autocorrect: false,
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _password,
                      enabled: !_busy,
                      decoration: InputDecoration(
                        labelText: 'Password',
                        suffixIcon: IconButton(
                          tooltip: _obscure ? 'Show password' : 'Hide password',
                          icon: Icon(
                            _obscure
                                ? Icons.visibility_outlined
                                : Icons.visibility_off_outlined,
                          ),
                          onPressed: () => setState(() => _obscure = !_obscure),
                        ),
                      ),
                      autofillHints: const [AutofillHints.password],
                      obscureText: _obscure,
                      onSubmitted: (_) => _submit(),
                    ),
                  ] else ...[
                    TextField(
                      controller: _address,
                      enabled: !_busy,
                      decoration: const InputDecoration(
                        labelText: 'Server address',
                        hintText: '192.168.1.10:8080',
                      ),
                      keyboardType: TextInputType.url,
                      textInputAction: TextInputAction.next,
                      autocorrect: false,
                      onSubmitted: (_) => _submit(),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _away,
                      enabled: !_busy,
                      decoration: const InputDecoration(
                        labelText: 'Away address (optional)',
                        hintText: 'books.tail1234.ts.net',
                        helperText: 'Tailscale or a tunnel, used when the first address doesn’t answer.',
                        helperMaxLines: 2,
                      ),
                      keyboardType: TextInputType.url,
                      textInputAction: TextInputAction.go,
                      autocorrect: false,
                      onSubmitted: (_) => _submit(),
                    ),
                  ],
                  if (_error != null) ...[
                    const SizedBox(height: 12),
                    InlineError(message: _error!),
                  ],
                  const SizedBox(height: 20),
                  Wrap(
                    spacing: 10,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      PillButton.primary(
                        label: _busy
                            ? (signIn ? 'Signing in…' : 'Connecting…')
                            : (signIn ? 'Sign in' : 'Connect'),
                        onPressed: _busy ? null : _submit,
                      ),
                      if (_asksCode)
                        TextButton(
                          onPressed: _busy
                              ? null
                              : () => setState(() {
                                  _asksCode = false;
                                  _error = null;
                                  _password.clear();
                                }),
                          child: const Text('Start again'),
                        )
                      else if (signIn)
                        TextButton(
                          onPressed: _busy ? null : widget.session.changeServer,
                          child: const Text('Change server'),
                        )
                      else
                        TextButton(
                          onPressed: _busy
                              ? null
                              : () => Navigator.of(context).push(
                                  MaterialPageRoute<void>(
                                    builder: (_) =>
                                        JoinPage(session: widget.session),
                                  ),
                                ),
                          child: const Text('I have an invite link'),
                        ),
                    ],
                  ),
                  if (_provider.isNotEmpty && !_asksCode) ...[
                    const SizedBox(height: 14),
                    PillButton.secondary(
                      label: 'Sign in with $_provider',
                      onPressed: _busy ? null : _useProvider,
                    ),
                  ],
                  if (widget.session.others.isNotEmpty) ...[
                    const SizedBox(height: 32),
                    const Eyebrow('Your other servers'),
                    for (final other in widget.session.others)
                      ServerTile(
                        key: ValueKey(other.account),
                        session: widget.session,
                        server: other,
                        onTap: _busy ? null : () => unawaited(_switchTo(other)),
                      ),
                  ],
                  if (widget.device case final device?)
                    _WithoutServer(device: device, session: widget.session),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Reading a file without a server, beside connecting to one (B11.3).
class _WithoutServer extends StatefulWidget {
  const _WithoutServer({required this.device, required this.session});
  final DeviceLibrary device;
  final Session session;

  @override
  State<_WithoutServer> createState() => _WithoutServerState();
}

class _WithoutServerState extends State<_WithoutServer> {
  @override
  void initState() {
    super.initState();
    // The button still works if the shelf can't be read, and says why.
    unawaited(widget.device.open().catchError((Object _) {}));
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.device,
    builder: (context, _) {
      final count = widget.device.books.length;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: 32),
          const Eyebrow('Without a server'),
          const SizedBox(height: 8),
          const Text('Read an EPUB, PDF, CBZ or CBR from this device.'),
          const SizedBox(height: 14),
          PillButton.secondary(
            label: 'Open a book',
            onPressed: () =>
                chooseAndOpen(context, widget.device, widget.session),
          ),
          if (count > 0)
            PaperListRow(
              title: 'On this device',
              trailing: count == 1 ? '1 book' : '$count books',
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => DeviceShelfPage(
                    device: widget.device,
                    session: widget.session,
                  ),
                ),
              ),
            ),
        ],
      );
    },
  );
}

/// The "On this network" list on the connect screen.
class _NearbyServers extends StatelessWidget {
  const _NearbyServers({
    required this.servers,
    required this.searching,
    required this.onSelect,
  });

  final List<DiscoveredServer> servers;
  final bool searching;
  final void Function(DiscoveredServer)? onSelect;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final caption = PaperText.caption.copyWith(color: c.textTertiary);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Eyebrow('On this network'),
        const SizedBox(height: 4),
        if (servers.isNotEmpty)
          for (final server in servers)
            PaperListRow(
              key: ValueKey('server ${server.name}'),
              title: server.name,
              trailing: server.label,
              onTap: onSelect == null ? null : () => onSelect!(server),
            )
        else if (searching)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 14),
            child: Row(
              children: [
                SizedBox.square(
                  dimension: 14,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: c.textTertiary,
                  ),
                ),
                const SizedBox(width: 10),
                Text('Looking for servers…', style: caption),
              ],
            ),
          )
        else
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 14),
            child: Text(
              Platform.isIOS
                  ? 'No servers found. Enter the address below, or check that '
                        'Local Network is on for Cafe in Settings › Privacy.'
                  : 'No servers found. Enter the address below.',
              style: caption,
            ),
          ),
      ],
    );
  }
}
