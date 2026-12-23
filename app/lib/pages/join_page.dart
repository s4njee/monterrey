import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../data/api.dart';
import '../data/session.dart';
import '../theme/paper_theme.dart';
import '../ui/paper_widgets.dart';
import 'common.dart';

/// Joining a server from an invite link (backlog B14.2): the link first, then a
/// password, and a username when the invite is for someone new.
class JoinPage extends StatefulWidget {
  const JoinPage({super.key, required this.session});
  final Session session;

  @override
  State<JoinPage> createState() => _JoinPageState();
}

class _JoinPageState extends State<JoinPage> {
  final _link = TextEditingController();
  final _username = TextEditingController();
  final _password = TextEditingController();
  final _confirm = TextEditingController();
  bool _busy = false;
  bool _obscure = true;
  String? _error;

  /// Whose invite it is; null name for someone new. Unset until the link is read.
  ({String? name})? _who;

  @override
  void dispose() {
    _link.dispose();
    _username.dispose();
    _password.dispose();
    _confirm.dispose();
    super.dispose();
  }

  String? _problem() => _who == null
      ? (_link.text.trim().isEmpty ? 'Paste your invite link.' : null)
      : _username.text.trim().isEmpty
      ? 'Choose a username.'
      : _password.text.length < minPasswordLength
      ? 'The password must be at least $minPasswordLength characters.'
      : _password.text != _confirm.text
      ? 'The passwords don’t match.'
      : null;

  Future<void> _submit() async {
    if (_busy) return;
    final problem = _problem();
    setState(() => _error = problem);
    if (problem != null) return;
    setState(() => _busy = true);
    try {
      if (_who == null) {
        final name = await widget.session.readInvite(_link.text);
        _username.text = name ?? '';
        _who = (name: name);
      } else {
        await widget.session.join(_link.text, _username.text, _password.text);
        TextInput.finishAutofillContext(); // offer to save the password
        if (mounted) Navigator.of(context).popUntil((route) => route.isFirst);
      }
    } catch (error) {
      _error = errorMessage(error, 'Could not join. Try again.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final who = _who;
    Widget field(
      TextEditingController controller,
      String label, {
      required List<String> hints,
      String? helper,
      bool secret = false,
      bool last = false,
    }) => Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: TextField(
        key: ValueKey(label),
        controller: controller,
        enabled: !_busy,
        obscureText: secret && _obscure,
        autocorrect: false,
        enableSuggestions: false,
        autofillHints: hints,
        textInputAction: last ? TextInputAction.done : TextInputAction.next,
        onSubmitted: last ? (_) => _submit() : null,
        decoration: InputDecoration(labelText: label, helperText: helper),
      ),
    );

    return Scaffold(
      appBar: AppBar(title: const Text('Join with an invite')),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: EdgeInsets.symmetric(
            horizontal: pageGutter(context),
            vertical: 16,
          ),
          child: Align(
            alignment: Alignment.topLeft,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 400),
              child: AutofillGroup(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      who == null
                          ? 'Paste the link the server’s administrator sent you.'
                          : who.name == null
                          ? 'Choose a username and a password for this server.'
                          : 'Welcome, ${who.name}. Choose a password to sign in with.',
                      style: TextStyle(color: c.textSecondary),
                    ),
                    const SizedBox(height: 20),
                    if (who == null)
                      field(_link, 'Invite link', hints: const [], last: true)
                    else ...[
                      if (who.name == null)
                        field(
                          _username,
                          'Username',
                          hints: const [AutofillHints.newUsername],
                          helper: 'Letters, digits, dots, dashes and _.',
                        ),
                      field(
                        _password,
                        'Password',
                        hints: const [AutofillHints.newPassword],
                        helper: 'At least $minPasswordLength characters.',
                        secret: true,
                      ),
                      field(
                        _confirm,
                        'Confirm password',
                        hints: const [AutofillHints.newPassword],
                        secret: true,
                        last: true,
                      ),
                      TextButton(
                        onPressed: _busy
                            ? null
                            : () => setState(() => _obscure = !_obscure),
                        child: Text(
                          _obscure ? 'Show passwords' : 'Hide passwords',
                        ),
                      ),
                    ],
                    if (_error != null) ...[
                      const SizedBox(height: 4),
                      InlineError(message: _error!),
                    ],
                    const SizedBox(height: 20),
                    PillButton.primary(
                      label: who == null
                          ? (_busy ? 'Checking…' : 'Continue')
                          : (_busy ? 'Joining…' : 'Join'),
                      onPressed: _busy ? null : _submit,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
