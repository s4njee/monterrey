// Emails a book to the reader's Kindle, through the server (backlog B12.3).
import 'package:material_ui/material_ui.dart';

import '../data/api.dart';
import '../data/models.dart';
import '../theme/paper_theme.dart';

/// Sends [book], asking for the Kindle's address the first time.
Future<void> sendToKindle(
  BuildContext context,
  MonterreyApi api,
  Book book,
) async {
  final messenger = ScaffoldMessenger.of(context);
  void say(String text, {bool change = false}) => messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(text),
        action: change
            ? SnackBarAction(
                label: 'Change address',
                onPressed: () {
                  if (context.mounted) _change(context, api, book);
                },
              )
            : null,
      ),
    );
  final kindle = await api.kindle();
  final from = kindle['from'] as String;
  if (from.isEmpty) {
    say(
      'Sending to Kindle isn’t set up on this server. An admin can, on the web.',
    );
    return;
  }
  final address = kindle['address'] as String;
  if (address.isEmpty) {
    if (context.mounted) await _change(context, api, book, kindle: kindle);
    return;
  }
  say('Sending to $address…');
  try {
    final sending = await api.sendToKindle(book.id);
    say(
      sending
          ? 'Still being sent to $address. A large book takes a few minutes.'
          : 'Sent to $address. It’s on your Kindle in a few minutes.',
      change: true,
    );
  } on AppError catch (error) {
    say(error.message, change: true);
  }
}

Future<void> _change(
  BuildContext context,
  MonterreyApi api,
  Book book, {
  Json? kindle,
}) async {
  final Json known;
  try {
    known = kindle ?? await api.kindle();
  } on AppError {
    return;
  }
  if (!context.mounted) return;
  final saved = await showDialog<bool>(
    context: context,
    builder: (_) => _KindleAddress(
      api: api,
      from: known['from'] as String,
      address: known['address'] as String,
    ),
  );
  if (saved == true && context.mounted) await sendToKindle(context, api, book);
}

/// Pops true once there's an address to send to.
class _KindleAddress extends StatefulWidget {
  const _KindleAddress({
    required this.api,
    required this.from,
    required this.address,
  });
  final MonterreyApi api;
  final String from;
  final String address;

  @override
  State<_KindleAddress> createState() => _KindleAddressState();
}

class _KindleAddressState extends State<_KindleAddress> {
  late final _address = TextEditingController(text: widget.address);
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _address.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final saved = await widget.api.setKindle(_address.text.trim());
      if (mounted) Navigator.pop(context, saved['address'] != '');
    } on AppError catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = error.message;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Your Kindle’s address'),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            controller: _address,
            autofocus: true,
            autocorrect: false,
            keyboardType: TextInputType.emailAddress,
            decoration: InputDecoration(
              hintText: 'name@kindle.com',
              errorText: _error,
              errorMaxLines: 3,
            ),
            onChanged: (_) => setState(() {}),
            onSubmitted: _busy ? null : (_) => _save(),
          ),
          const SizedBox(height: 12),
          Text(
            'It’s at Amazon under Manage Your Content and Devices, '
            'Preferences, Personal Document Settings. Add ${widget.from} to '
            'the approved senders there too, or Amazon drops the book.',
            style: PaperText.caption.copyWith(
              color: context.colors.textSecondary,
            ),
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: _busy ? null : () => Navigator.pop(context, false),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed:
            _busy || (_address.text.trim().isEmpty && widget.address.isEmpty)
            ? null
            : _save,
        child: Text(
          _address.text.trim().isEmpty ? 'Forget it' : 'Save and send',
        ),
      ),
    ],
  );
}
