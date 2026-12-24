import 'package:material_ui/material_ui.dart';

import '../data/models.dart';
import '../data/session.dart';
import 'common.dart';

/// The account's devices, browsers and catalog tokens (B12.6): rename any of
/// them, and sign out any but this one, which signs out in Settings.
class DevicesPage extends StatefulWidget {
  const DevicesPage({super.key, required this.session});
  final Session session;

  @override
  State<DevicesPage> createState() => _DevicesPageState();
}

class _DevicesPageState extends State<DevicesPage> {
  List<Json>? _devices;
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final devices = await widget.session.devices();
      if (mounted) {
        setState(() {
          _devices = devices;
          _error = null;
        });
      }
    } catch (error) {
      if (mounted) {
        setState(
          () => _error = errorMessage(error, 'Could not load your devices.'),
        );
      }
    }
  }

  /// Runs [change], then shows the list as the server has it.
  Future<void> _change(Future<void> Function() change, String failure) async {
    setState(() => _busy = true);
    try {
      await change();
      await _load();
    } catch (error) {
      if (mounted) setState(() => _error = errorMessage(error, failure));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _rename(Json device) async {
    final name = await showDialog<String>(
      context: context,
      builder: (context) =>
          DeviceNameDialog(initial: device['name'] as String?),
    );
    if (name == null || !mounted) return;
    final session = widget.session;
    await _change(
      () async => device['current'] == true
          ? session.renameDevice(name)
          : session.renameOtherDevice(device['id'] as int, name),
      'Could not rename this device.',
    );
  }

  Future<void> _signOut(Json device) async {
    final scope = device['scope'];
    final token = scope != null;
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(switch (scope) {
          null => 'Sign out device',
          'opds' => 'Revoke catalog token',
          _ => 'Revoke script token',
        }),
        content: Text(
          token
              ? 'Reading apps that use “${_name(device)}” will lose your library.'
              : '“${_name(device)}” will need your password to sync again. '
                    'Its downloaded books stay on it.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(token ? 'Revoke' : 'Sign out'),
          ),
        ],
      ),
    );
    if (sure != true || !mounted) return;
    await _change(
      () => widget.session.signOutDevice(device['id'] as int),
      'Could not sign out this device.',
    );
  }

  String _name(Json device) {
    final name = device['name'] as String? ?? '';
    return name.isEmpty ? 'Unnamed' : name;
  }

  IconData _icon(Json device) => switch (device) {
    {'scope': 'opds'} => Icons.rss_feed,
    {'scope': _?} => Icons.terminal,
    {'kind': 'session'} => Icons.language,
    {'platform': 'linux' || 'macos' || 'windows'} => Icons.computer_outlined,
    _ => Icons.tablet_outlined,
  };

  String _details(Json device) {
    final kind = switch (device) {
      {'scope': 'opds'} => 'Catalog token',
      {'scope': 'read'} => 'Script token, read only',
      {'scope': _?} => 'Script token, read and write',
      {'kind': 'session'} => 'Browser',
      _ => 'App',
    };
    if (device['current'] == true) return '$kind · This device';
    final used = device['lastUsedAt'] as int?;
    if (used == null) return '$kind · Not used yet';
    final date = DateTime.fromMillisecondsSinceEpoch(used * 1000);
    return '$kind · Last used '
        '${MaterialLocalizations.of(context).formatMediumDate(date)}';
  }

  @override
  Widget build(BuildContext context) {
    final devices = _devices;
    final error = _error;
    return Scaffold(
      appBar: AppBar(title: const Text('Your devices')),
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          padding: EdgeInsets.symmetric(
            horizontal: pageGutter(context),
            vertical: 12,
          ),
          children: [
            if (error != null) InlineError(message: error, onRetry: _load),
            if (devices == null && error == null)
              const LinearProgressIndicator(),
            for (final device in devices ?? const <Json>[])
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(_icon(device)),
                title: Text(_name(device)),
                subtitle: Text(_details(device)),
                trailing: PopupMenuButton<Future<void> Function(Json)>(
                  tooltip: 'Options for ${_name(device)}',
                  enabled: !_busy,
                  onSelected: (action) => action(device),
                  itemBuilder: (_) => [
                    PopupMenuItem(value: _rename, child: const Text('Rename')),
                    if (device['current'] != true)
                      PopupMenuItem(
                        value: _signOut,
                        child: Text(
                          device['scope'] != null ? 'Revoke' : 'Sign out',
                        ),
                      ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class DeviceNameDialog extends StatefulWidget {
  const DeviceNameDialog({super.key, this.initial});

  final String? initial;

  @override
  State<DeviceNameDialog> createState() => _DeviceNameDialogState();
}

class _DeviceNameDialogState extends State<DeviceNameDialog> {
  late final _name = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _save() {
    if (_name.text.trim().isNotEmpty) Navigator.pop(context, _name.text);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: const Text('Device name'),
    content: SizedBox(
      width: 400,
      child: TextField(
        controller: _name,
        autofocus: true,
        maxLength: 64,
        textCapitalization: TextCapitalization.words,
        decoration: const InputDecoration(
          labelText: 'Name',
          helperText: 'Shown when you continue reading on another device.',
          helperMaxLines: 2,
        ),
        onSubmitted: (_) => _save(),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      ListenableBuilder(
        listenable: _name,
        builder: (context, _) => TextButton(
          onPressed: _name.text.trim().isEmpty ? null : _save,
          child: const Text('Save'),
        ),
      ),
    ],
  );
}
