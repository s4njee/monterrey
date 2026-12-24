// Private shelves and the app lock (backlog B14.10).
import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../data/models.dart';
import '../data/series.dart' show bookCount;
import '../data/session.dart';
import '../ui/paper_widgets.dart';
import 'choose_books.dart' show say;
import 'common.dart';

/// Unlocks private shelves with Face ID, a fingerprint, the PIN or the password.
Future<void> unlockPrivate(BuildContext context, Session session) async {
  if (await session.private.unlockWithDevice() || !context.mounted) return;
  await showDialog<bool>(
    context: context,
    builder: (_) => PinDialog(
      title: 'Unlock private shelves',
      action: 'Unlock',
      act: ({pin, password}) =>
          session.private.unlock(pin: pin, password: password),
    ),
  );
}

/// The lock in the library's header, for a reader who keeps something private.
class PrivateLockButton extends StatelessWidget {
  const PrivateLockButton({super.key, required this.session});

  final Session session;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: session.private,
    builder: (context, _) {
      final shelves = session.private;
      if (!shelves.on) return const SizedBox.shrink();
      return IconButton(
        tooltip: shelves.unlocked
            ? 'Lock private shelves'
            : 'Unlock private shelves',
        icon: Icon(shelves.unlocked ? Icons.lock_open : Icons.lock_outline),
        onPressed: () => unawaited(
          shelves.unlocked ? shelves.lock() : unlockPrivate(context, session),
        ),
      );
    },
  );
}

/// Asks for the PIN, or the account's password when it's forgotten. Pops true
/// once [act] has taken it.
class PinDialog extends StatefulWidget {
  const PinDialog({
    super.key,
    required this.title,
    required this.action,
    required this.act,
  });

  final String title;
  final String action;
  final Future<void> Function({String? pin, String? password}) act;

  @override
  State<PinDialog> createState() => _PinDialogState();
}

class _PinDialogState extends State<PinDialog> {
  final _text = TextEditingController();
  bool _forgotten = false;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final given = _text.text;
    if (_busy || given.isEmpty) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await (_forgotten ? widget.act(password: given) : widget.act(pin: given));
      if (mounted) Navigator.pop(context, true);
    } catch (error) {
      if (!mounted) return;
      _text.clear();
      setState(() {
        _busy = false;
        _error = errorMessage(error, 'Could not check that. Try again.');
      });
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: Text(widget.title),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextField(
          controller: _text,
          autofocus: true,
          obscureText: true,
          autocorrect: false,
          enableSuggestions: false,
          onSubmitted: (_) => unawaited(_submit()),
          decoration: InputDecoration(
            labelText: _forgotten ? 'Your account’s password' : 'PIN',
            errorText: _error,
            errorMaxLines: 4,
          ),
        ),
        TextButton(
          onPressed: _busy
              ? null
              : () => setState(() {
                  _forgotten = !_forgotten;
                  _error = null;
                  _text.clear();
                }),
          child: Text(_forgotten ? 'Use the PIN' : 'Forgot the PIN?'),
        ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context, false),
        child: const Text('Cancel'),
      ),
      TextButton(
        onPressed: _busy ? null : () => unawaited(_submit()),
        child: Text(widget.action),
      ),
    ],
  );
}

/// Chooses a PIN, typed twice. Pops true once [act] has taken it.
class NewPinDialog extends StatefulWidget {
  const NewPinDialog({super.key, required this.act});

  final Future<void> Function(String pin) act;

  @override
  State<NewPinDialog> createState() => _NewPinDialogState();
}

class _NewPinDialogState extends State<NewPinDialog> {
  final _pin = TextEditingController();
  final _again = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _pin.dispose();
    _again.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    final length = _pin.text.characters.length;
    final wrong = length < 4 || length > 32
        ? 'Choose a PIN of 4 to 32 characters.'
        : _pin.text != _again.text
        ? 'The two PINs are different.'
        : null;
    setState(() => _error = wrong);
    if (wrong != null) return;
    setState(() => _busy = true);
    try {
      await widget.act(_pin.text);
      if (mounted) Navigator.pop(context, true);
    } catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = errorMessage(error, 'Could not save the PIN. Try again.');
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: const Text('Choose a PIN'),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final (controller, label) in [
          (_pin, 'New PIN'),
          (_again, 'New PIN again'),
        ])
          TextField(
            controller: controller,
            autofocus: controller == _pin,
            obscureText: true,
            autocorrect: false,
            enableSuggestions: false,
            textInputAction: controller == _pin
                ? TextInputAction.next
                : TextInputAction.done,
            onSubmitted: controller == _again
                ? (_) => unawaited(_submit())
                : null,
            decoration: InputDecoration(
              labelText: label,
              errorText: controller == _again ? _error : null,
              errorMaxLines: 4,
            ),
          ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context, false),
        child: const Text('Cancel'),
      ),
      TextButton(
        onPressed: _busy ? null : () => unawaited(_submit()),
        child: const Text('Save'),
      ),
    ],
  );
}

/// Settings, Privacy: locking the app, and private shelves.
class PrivatePage extends StatefulWidget {
  const PrivatePage({super.key, required this.session});

  final Session session;

  @override
  State<PrivatePage> createState() => _PrivatePageState();
}

class _PrivatePageState extends State<PrivatePage> {
  Session get _session => widget.session;

  /// Whether the device can ask for a passcode, and for a face or fingerprint.
  bool _passcode = false;
  bool _biometric = false;
  List<LibrarySummary> _libraries = const [];

  @override
  void initState() {
    super.initState();
    _session.private.addListener(_loadLibraries);
    unawaited(_session.private.refresh());
    unawaited(_loadLibraries());
    unawaited(_askDevice());
  }

  @override
  void dispose() {
    _session.private.removeListener(_loadLibraries);
    super.dispose();
  }

  Future<void> _askDevice() async {
    final passcode = await _session.appLock.device.available();
    final biometric = await _session.private.device.available(
      biometricOnly: true,
    );
    if (mounted) {
      setState(() {
        _passcode = passcode;
        _biometric = biometric;
      });
    }
  }

  Future<void> _loadLibraries() async {
    // The server's, when it answers: a library that was private while the
    // others were saved isn't among those.
    var libraries = await _session.savedLibraries();
    if (_session.private.unlocked) {
      try {
        libraries = await _session.api?.libraries() ?? libraries;
      } catch (_) {
        // Offline: those saved.
      }
    }
    if (mounted) setState(() => _libraries = libraries);
  }

  Future<void> _try(Future<void> Function() work) async {
    try {
      await work();
    } catch (error) {
      if (mounted) {
        say(context, errorMessage(error, 'Could not change that. Try again.'));
      }
    }
  }

  Future<void> _newPin({String? old, String? password}) async {
    await showDialog<bool>(
      context: context,
      builder: (_) => NewPinDialog(
        act: (pin) =>
            _session.private.setPin(pin, old: old, password: password),
      ),
    );
  }

  Future<void> _changePin() async {
    String? old;
    String? known;
    final proved = await showDialog<bool>(
      context: context,
      builder: (_) => PinDialog(
        title: 'Change the PIN',
        action: 'Continue',
        act: ({pin, password}) async {
          await _session.private.unlock(pin: pin, password: password);
          (old, known) = (pin, password);
        },
      ),
    );
    if (proved == true && mounted) await _newPin(old: old, password: known);
  }

  Future<void> _turnOff() => showDialog<bool>(
    context: context,
    builder: (_) => PinDialog(
      title: 'Turn off private shelves',
      action: 'Turn off',
      act: _session.private.turnOff,
    ),
  );

  @override
  Widget build(BuildContext context) {
    final shelves = _session.private;
    final lock = _session.appLock;
    return Scaffold(
      appBar: AppBar(title: const Text('Privacy')),
      body: ListenableBuilder(
        listenable: Listenable.merge([shelves, lock]),
        builder: (context, _) => ListView(
          padding: EdgeInsets.symmetric(
            horizontal: pageGutter(context),
            vertical: 12,
          ),
          children: [
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Lock Cafe'),
              subtitle: Text(
                _passcode || lock.on
                    ? 'Ask for your face, a fingerprint or this device’s passcode '
                          'to open the app, and after a minute away from it.'
                    : 'Set a passcode in this device’s own settings first.',
              ),
              value: lock.on,
              onChanged: _passcode || lock.on
                  ? (on) => unawaited(lock.set(on))
                  : null,
            ),
            const Divider(),
            const ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text('Private shelves'),
              subtitle: Text(
                'Books and libraries you make private stay out of your library, '
                'home, search, history and statistics, on every device, until '
                'you unlock them. They’re hidden from someone using your '
                'screen; they aren’t encrypted.',
              ),
            ),
            if (!shelves.on)
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: PillButton.secondary(
                  label: 'Choose a PIN',
                  onPressed: () => unawaited(_newPin()),
                ),
              )
            else ...[
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(
                  shelves.unlocked ? Icons.lock_open : Icons.lock_outline,
                ),
                title: Text(shelves.unlocked ? 'Unlocked' : 'Locked'),
                subtitle: Text(
                  shelves.unlocked
                      ? '${bookCount(shelves.books.length)} private. To add one, '
                            'choose “Make private” in its menu.'
                      : 'Tap to unlock.',
                ),
                onTap: () => unawaited(
                  shelves.unlocked
                      ? shelves.lock()
                      : unlockPrivate(context, _session),
                ),
              ),
              if (shelves.unlocked) ...[
                if (_biometric || shelves.biometric)
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Unlock with your face or fingerprint'),
                    subtitle: const Text(
                      'Anyone whose face or finger this device knows can then '
                      'unlock them.',
                    ),
                    value: shelves.biometric,
                    onChanged: (on) =>
                        unawaited(_try(() => shelves.setBiometric(on))),
                  ),
                for (final library in _libraries)
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(library.name),
                    subtitle: const Text('Keep this library private'),
                    value: shelves.libraries.contains(library.id),
                    onChanged: (on) => unawaited(
                      _try(() => shelves.mark(on, libraries: [library.id])),
                    ),
                  ),
              ],
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Change the PIN'),
                onTap: () => unawaited(_changePin()),
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Turn off private shelves'),
                onTap: () => unawaited(_turnOff()),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
