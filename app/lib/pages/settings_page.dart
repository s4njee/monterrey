import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:share_plus/share_plus.dart';

import '../data/keep_ready.dart';
import '../data/frame_log.dart';
import '../data/models.dart';
import '../data/session.dart';
import '../theme/accent.dart';
import 'change_password_page.dart';
import 'choose_books.dart';
import 'common.dart';
import 'devices_page.dart';
import 'download_widgets.dart';
import 'manga_page.dart';
import 'private_page.dart';
import 'servers_page.dart';
import 'words_page.dart';
import '../build_info.dart';
import '../ui/paper_widgets.dart';

/// Storage limits offered for downloads, in bytes (0: no limit).
const storageLimits = [
  0,
  1 << 30,
  2 << 30,
  5 << 30,
  10 << 30,
  20 << 30,
  50 << 30,
];

const themeLabels = {
  ThemeMode.system: 'System',
  ThemeMode.light: 'Paper',
  ThemeMode.dark: 'Night',
};

class SettingsPage extends StatefulWidget {
  const SettingsPage({
    super.key,
    required this.session,
    this.showDownloads = true,
  });
  final Session session;
  final bool showDownloads;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  late Future<List<Book>> _books = widget.session.offlineBooks();
  String? _error;
  bool _busy = false;

  /// Private books, whose titles aren't shown in the queue while locked.
  Set<String> _hidden = const {};

  @override
  void initState() {
    super.initState();
    unawaited(_findHidden());
    widget.session.downloads.completed.addListener(_refreshDownloads);
    widget.session.private.addListener(_refreshDownloads);
  }

  @override
  void dispose() {
    widget.session.downloads.completed.removeListener(_refreshDownloads);
    widget.session.private.removeListener(_refreshDownloads);
    super.dispose();
  }

  Future<void> _editAway() async {
    final session = widget.session;
    final input = await showDialog<String>(
      context: context,
      builder: (context) => _AwayDialog(initial: session.away?.toString()),
    );
    if (input == null || !mounted) return;
    try {
      await session.setAway(input);
      if (mounted) setState(() => _error = null);
    } catch (error) {
      if (mounted) {
        setState(
          () => _error = errorMessage(error, 'Could not save the address.'),
        );
      }
    }
  }

  Future<void> _renameDevice() async {
    final session = widget.session;
    final input = await showDialog<String>(
      context: context,
      builder: (context) => DeviceNameDialog(initial: session.deviceName),
    );
    if (input == null || !mounted) return;
    try {
      await session.renameDevice(input);
      if (mounted) setState(() => _error = null);
    } catch (error) {
      if (mounted) {
        setState(
          () => _error = errorMessage(error, 'Could not rename this device.'),
        );
      }
    }
  }

  Future<void> _removeFinished() async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Remove finished books'),
        content: const Text(
          'Delete the downloads of the books you’ve finished? They stay on the server.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (sure != true || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    try {
      final removed = await widget.session.removeFinished();
      messenger.showSnackBar(
        SnackBar(
          content: Text(switch (removed) {
            0 => 'No finished books were downloaded.',
            1 => 'Removed 1 finished book.',
            _ => 'Removed $removed finished books.',
          }),
        ),
      );
    } catch (_) {
      if (mounted) {
        setState(() => _error = 'Could not remove finished books. Try again.');
      }
    }
    if (mounted) _refreshDownloads();
  }

  Future<void> _setLimit(int bytes) async {
    try {
      await widget.session.setStorageLimit(bytes);
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = 'Could not apply the storage limit. Try again.',
        );
      }
    }
    if (mounted) _refreshDownloads();
  }

  Future<void> _remove(Book book) async {
    try {
      await widget.session.removeDownload(book);
      if (mounted) _refreshDownloads();
    } catch (_) {
      if (mounted) {
        setState(() => _error = 'Could not remove this download. Try again.');
      }
    }
  }

  Future<void> _findHidden() async {
    final hidden = await widget.session.hiddenIds();
    if (mounted) setState(() => _hidden = hidden);
  }

  void _refreshDownloads() {
    unawaited(_findHidden());
    final books = widget.session.offlineBooks();
    setState(() {
      _books = books;
    });
  }

  Future<void> _changePassword() async {
    final changed = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => ChangePasswordPage(session: widget.session),
      ),
    );
    if (changed == true && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Password changed. Your other devices were signed out.',
          ),
        ),
      );
    }
  }

  Future<void> _signOut() async {
    final remove = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Sign out'),
        content: const Text(
          'Keep your books for the next time you sign in, or remove them to free up storage.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Keep downloads'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete downloads'),
          ),
        ],
      ),
    );
    if (remove == null || !mounted) return;
    setState(() => _busy = true);
    try {
      await widget.session.signOut(removeDownloads: remove);
    } catch (error) {
      if (mounted) {
        setState(
          () => _error = errorMessage(error, 'Could not sign out. Try again.'),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// The hidden switch for frame times (B16.2): on, then off and shared.
  Future<void> _logFrames() async {
    final box = context.findRenderObject();
    final log = FrameLog.instance;
    try {
      if (!log.on.value) {
        await log.start();
        if (mounted) {
          say(context, 'Logging frame times until you stop it here.');
        }
        return;
      }
      final file = await log.stop();
      await SharePlus.instance.share(
        ShareParams(
          files: [XFile(file.path, mimeType: 'text/csv')],
          sharePositionOrigin: box is RenderBox
              ? box.localToGlobal(Offset.zero) & box.size
              : null,
        ),
      );
    } catch (_) {
      if (mounted) say(context, 'Could not log frame times.');
    }
  }

  String _syncStatus(Session session) {
    final synced = session.lastSyncedAt;
    final text = synced == null
        ? 'Waiting for first sync'
        : (() {
            final date = DateTime.fromMillisecondsSinceEpoch(synced);
            final locale = MaterialLocalizations.of(context);
            return 'Last sync ${locale.formatShortDate(date)} at ${locale.formatTimeOfDay(TimeOfDay.fromDateTime(date))}';
          })();
    final count = session.pendingChanges;
    return '$text · $count pending';
  }

  @override
  Widget build(BuildContext context) {
    final session = widget.session;
    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ListenableBuilder(
        listenable: Listenable.merge([
          session,
          session.syncUpdates,
          session.syncsDone,
        ]),
        builder: (context, _) => ListView(
          padding: EdgeInsets.symmetric(
            horizontal: pageGutter(context),
            vertical: 12,
          ),
          children: [
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(session.username ?? ''),
              subtitle: Text(
                session.away == null
                    ? session.server.toString()
                    : 'Home: ${session.server}${session.usingAway ? '' : ' · in use'}',
              ),
              leading: const Icon(Icons.person_outline),
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.dns_outlined),
              title: const Text('Servers'),
              subtitle: Text(
                session.others.isEmpty
                    ? 'Add another server beside this one'
                    : 'Also ${session.others.map((o) => o.label).join(', ')}',
              ),
              enabled: !_busy,
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => ServersPage(session: session),
                ),
              ),
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.travel_explore_outlined),
              title: const Text('Away address'),
              subtitle: Text(
                session.away == null
                    ? 'None. Add a Tailscale or tunnel address for reading away from home.'
                    : '${session.away}${session.usingAway ? ' · in use' : ''}',
              ),
              enabled: !_busy,
              onTap: _editAway,
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.tablet_outlined),
              title: const Text('This device'),
              subtitle: Text(session.deviceName ?? 'Named by its model'),
              trailing: const Icon(Icons.edit_outlined),
              enabled: !_busy,
              onTap: _renameDevice,
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.devices_outlined),
              title: const Text('Your devices'),
              subtitle: const Text('Everything signed in to your account'),
              enabled: !_busy,
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => DevicesPage(session: session),
                ),
              ),
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.lock_outline),
              title: const Text('Change password'),
              enabled: !_busy,
              onTap: _changePassword,
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.visibility_off_outlined),
              title: const Text('Privacy'),
              subtitle: const Text('Private shelves, and locking the app'),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => PrivatePage(session: session),
                ),
              ),
            ),
            SettingTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Appearance'),
              trailing: DropdownButton<ThemeMode>(
                value: session.theme,
                onChanged: (theme) {
                  if (theme != null) session.setTheme(theme);
                },
                items: [
                  for (final entry in themeLabels.entries)
                    DropdownMenuItem(
                      value: entry.key,
                      child: Text(entry.value),
                    ),
                ],
              ),
            ),
            SettingTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Accent colour'),
              trailing: DropdownButton<AppAccent>(
                value: session.accent,
                onChanged: (accent) {
                  if (accent != null) session.setAccent(accent);
                },
                items: [
                  for (final accent in AppAccent.values)
                    DropdownMenuItem(
                      value: accent,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 14,
                            height: 14,
                            decoration: BoxDecoration(
                              color: accent.swatch(
                                night:
                                    Theme.of(context).brightness ==
                                    Brightness.dark,
                              ),
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(accent.label),
                        ],
                      ),
                    ),
                ],
              ),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('E-ink screen'),
              subtitle: const Text(
                'Black on white, and nothing moves. On this device only.',
              ),
              value: session.eInk,
              onChanged: (on) => unawaited(session.setEInk(on)),
            ),
            if (session.eInk)
              SettingTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Redraw the whole screen'),
                subtitle: const Text(
                  'Clears what earlier pages leave behind while reading.',
                ),
                trailing: DropdownButton<int>(
                  value: session.eInkRefresh,
                  onChanged: (turns) {
                    if (turns != null) unawaited(session.setEInkRefresh(turns));
                  },
                  items: [
                    for (final turns in Session.eInkRefreshes)
                      DropdownMenuItem(
                        value: turns,
                        child: Text(switch (turns) {
                          0 => 'Never',
                          1 => 'Every turn',
                          _ => 'Every $turns turns',
                        }),
                      ),
                  ],
                ),
              ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.style_outlined),
              title: const Text('Words'),
              subtitle: const Text('Looking up, translating and flash cards'),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => WordsPage(session: session),
                ),
              ),
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.explore_outlined),
              title: const Text('Manga and comics'),
              subtitle: const Text('What you can read free, and what to keep'),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => MangaPage(session: session),
                ),
              ),
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.sync),
              title: const Text('Sync'),
              subtitle: Text(_syncStatus(session)),
              trailing: IconButton(
                tooltip: 'Sync now',
                icon: const Icon(Icons.refresh),
                onPressed: () => session.syncNow(),
              ),
            ),
            const Divider(),
            if (widget.showDownloads)
              FutureBuilder(
                future: _books,
                builder: (context, snapshot) {
                  final books = snapshot.data;
                  if (snapshot.hasError) {
                    return InlineError(
                      message: 'Could not load downloads.',
                      onRetry: _refreshDownloads,
                    );
                  }
                  if (books == null) return const LinearProgressIndicator();
                  final bytes = books.fold(0, (sum, book) => sum + book.size);
                  final limit = session.storageLimit;
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Downloads'),
                        subtitle: Text(
                          [
                            books.isEmpty
                                ? 'No downloaded books'
                                : '${books.length} ${books.length == 1 ? 'book' : 'books'} · ${sizeLabel(bytes)}',
                            if (limit > 0) 'limit ${sizeLabel(limit)}',
                          ].join(' · '),
                        ),
                      ),
                      ListenableBuilder(
                        listenable: session.downloads,
                        builder: (context, _) => Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            for (final item in session.downloads.items(
                              session.account,
                            ))
                              if (!_hidden.contains(item.bookId))
                                Padding(
                                  padding: const EdgeInsets.only(bottom: 8),
                                  child: DownloadControls(
                                    session: session,
                                    item: item,
                                    showTitle: true,
                                  ),
                                ),
                          ],
                        ),
                      ),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Download the next book on Wi-Fi'),
                        subtitle: const Text(
                          'As you near the end of a downloaded book.',
                        ),
                        value: session.downloadsNext,
                        onChanged: (value) =>
                            unawaited(session.setDownloadsNext(value)),
                      ),
                      if (session.readySources.isNotEmpty)
                        const ListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text('Kept ready'),
                          subtitle: Text(
                            'Their next $readyCount unread books come down on '
                            'Wi-Fi as you finish others.',
                          ),
                        ),
                      for (final source in session.readySources)
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text(source.name),
                          trailing: IconButton(
                            tooltip: 'Stop keeping ${source.name} ready',
                            icon: const Icon(Icons.close),
                            onPressed: () =>
                                unawaited(session.setKeepsReady(source, false)),
                          ),
                        ),
                      SettingTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Storage limit'),
                        subtitle: const Text(
                          'Over it, the downloads of finished books go, oldest finished first.',
                        ),
                        trailing: DropdownButton<int>(
                          value: storageLimits.contains(limit) ? limit : null,
                          hint: Text(sizeLabel(limit)),
                          onChanged: (value) {
                            if (value != null) _setLimit(value);
                          },
                          items: [
                            for (final bytes in storageLimits)
                              DropdownMenuItem(
                                value: bytes,
                                child: Text(
                                  bytes == 0 ? 'No limit' : sizeLabel(bytes),
                                ),
                              ),
                          ],
                        ),
                      ),
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(Icons.cleaning_services_outlined),
                        title: const Text('Remove finished books'),
                        onTap: _removeFinished,
                      ),
                      for (final book in books)
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text(book.title),
                          subtitle: Text(sizeLabel(book.size)),
                          trailing: IconButton(
                            tooltip: 'Remove download',
                            icon: const Icon(Icons.delete_outline),
                            onPressed: () => _remove(book),
                          ),
                        ),
                    ],
                  );
                },
              ),
            const Divider(),
            ValueListenableBuilder(
              valueListenable: FrameLog.instance.on,
              builder: (context, logging, _) => ListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('About Cafe'),
                subtitle: logging
                    ? const Text(
                        'Logging frame times. Press and hold to stop and share.',
                      )
                    : null,
                onLongPress: _logFrames,
                onTap: () => showAboutDialog(
                  context: context,
                  applicationName: 'Cafe',
                  applicationVersion: appVersionLabel,
                  applicationLegalese: 'A self-hosted EPUB and comic reader.',
                ),
              ),
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Open-source licences'),
              onTap: () =>
                  showLicensePage(context: context, applicationName: 'Cafe'),
            ),
            if (_error != null) InlineError(message: _error!),
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Sign out'),
              enabled: !_busy,
              onTap: _signOut,
            ),
          ],
        ),
      ),
    );
  }
}

/// Add, change or clear the away address. The dialog owns its text field's
/// controller, so it lives until the dialog has finished closing.
class _AwayDialog extends StatefulWidget {
  const _AwayDialog({this.initial});

  final String? initial;

  @override
  State<_AwayDialog> createState() => _AwayDialogState();
}

class _AwayDialogState extends State<_AwayDialog> {
  late final _address = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _address.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: const Text('Away address'),
    content: TextField(
      controller: _address,
      autofocus: true,
      autocorrect: false,
      keyboardType: TextInputType.url,
      decoration: const InputDecoration(
        labelText: 'Tailscale or tunnel address',
        hintText: 'books.tail1234.ts.net',
        helperText: 'Leave empty for none.',
      ),
      onSubmitted: (value) => Navigator.pop(context, value),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      TextButton(
        onPressed: () => Navigator.pop(context, _address.text),
        child: const Text('Save'),
      ),
    ],
  );
}
