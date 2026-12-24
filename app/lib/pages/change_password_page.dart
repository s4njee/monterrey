import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../data/api.dart';
import '../data/session.dart';
import '../theme/paper_theme.dart';
import '../ui/paper_widgets.dart';
import 'common.dart';

/// Change your own password from Settings. Pops `true` once changed; this device
/// stays signed in, the user's other devices and browsers are signed out.
class ChangePasswordPage extends StatefulWidget {
  const ChangePasswordPage({super.key, required this.session});
  final Session session;

  @override
  State<ChangePasswordPage> createState() => _ChangePasswordPageState();
}

class _ChangePasswordPageState extends State<ChangePasswordPage> {
  final _current = TextEditingController();
  final _next = TextEditingController();
  final _confirm = TextEditingController();
  bool _busy = false;
  bool _obscure = true;
  String? _error;

  @override
  void dispose() {
    _current.dispose();
    _next.dispose();
    _confirm.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    final error = _current.text.isEmpty
        ? 'Enter your current password.'
        : _next.text.length < minPasswordLength
        ? 'The new password must be at least $minPasswordLength characters.'
        : _next.text != _confirm.text
        ? 'The new passwords don’t match.'
        : null;
    if (error != null) {
      setState(() => _error = error);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.session.changePassword(_current.text, _next.text);
      TextInput.finishAutofillContext(); // offer to save the new password
      if (mounted) Navigator.of(context).pop(true);
    } catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = errorMessage(error, 'Could not change the password.');
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    Widget field(
      TextEditingController controller,
      String label, {
      required List<String> hints,
      String? helper,
      bool last = false,
    }) => TextField(
      controller: controller,
      enabled: !_busy,
      obscureText: _obscure,
      autocorrect: false,
      enableSuggestions: false,
      autofillHints: hints,
      textInputAction: last ? TextInputAction.done : TextInputAction.next,
      onSubmitted: last ? (_) => _submit() : null,
      decoration: InputDecoration(labelText: label, helperText: helper),
    );

    return Scaffold(
      appBar: AppBar(title: const Text('Change password')),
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
                      'Your other devices and browsers will be signed out. '
                      'This one stays signed in.',
                      style: TextStyle(color: c.textSecondary),
                    ),
                    const SizedBox(height: 20),
                    field(
                      _current,
                      'Current password',
                      hints: const [AutofillHints.password],
                    ),
                    const SizedBox(height: 12),
                    field(
                      _next,
                      'New password',
                      hints: const [AutofillHints.newPassword],
                      helper: 'At least $minPasswordLength characters.',
                    ),
                    const SizedBox(height: 12),
                    field(
                      _confirm,
                      'Repeat password',
                      hints: const [AutofillHints.newPassword],
                      last: true,
                    ),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton(
                        onPressed: _busy
                            ? null
                            : () => setState(() => _obscure = !_obscure),
                        child: Text(
                          _obscure ? 'Show passwords' : 'Hide passwords',
                        ),
                      ),
                    ),
                    if (_error != null) ...[
                      const SizedBox(height: 4),
                      InlineError(message: _error!),
                    ],
                    const SizedBox(height: 20),
                    PillButton.primary(
                      label: _busy ? 'Changing…' : 'Change password',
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
