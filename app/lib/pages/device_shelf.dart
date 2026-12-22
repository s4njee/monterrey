// "On this device" (backlog B11.3): the books opened here without a server.
import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../data/device_library.dart';
import '../data/models.dart';
import '../data/session.dart';
import '../theme/paper_theme.dart';
import '../ui/paper_widgets.dart';
import 'common.dart';
import 'open_books.dart';
import 'shelf_items.dart';

/// Sends [books] to the library of [session], with their places and notes.
Future<void> uploadDeviceBooks(
  BuildContext context,
  DeviceLibrary device,
  Session session,
  List<Book> books,
) async {
  final open = await showUploads(context, [
    for (final book in books)
      UploadJob(
        book.title,
        (onChange) => device.upload(book, session.api!, onChange: onChange),
        (sent) => device.move(book, sent.id, session),
      ),
  ]);
  if (open != null && context.mounted) await readBook(context, session, open);
}

class DeviceShelfPage extends StatefulWidget {
  const DeviceShelfPage({
    super.key,
    required this.device,
    required this.session,
  });

  final DeviceLibrary device;

  /// The server's session, signed in or not.
  final Session session;

  @override
  State<DeviceShelfPage> createState() => _DeviceShelfPageState();
}

class _DeviceShelfPageState extends State<DeviceShelfPage> {
  late final Future<void> _opening = widget.device.open();

  /// Whether books can go to the server; null while it's asked.
  bool? _admin;

  @override
  void initState() {
    super.initState();
    unawaited(
      mayUpload(widget.session).then((admin) {
        if (mounted) setState(() => _admin = admin);
      }),
    );
  }

  Future<void> _remove(Book book) async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Remove “${book.title}”?'),
        content: const Text(
          'The copy in Cafe is deleted, with your place, highlights and notes '
          'in it. The file you opened it from isn’t touched.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (sure != true) return;
    try {
      await widget.device.remove(book);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Could not remove the book. Try again.'),
          ),
        );
      }
    }
  }

  Future<void> _menu(Book book, Offset at) async {
    final area = Overlay.of(context).context.findRenderObject()! as RenderBox;
    final action = await showMenu<VoidCallback>(
      context: context,
      position: RelativeRect.fromRect(at & Size.zero, Offset.zero & area.size),
      items: [
        PopupMenuItem(
          value: () => unawaited(readBook(context, widget.device, book)),
          child: const Text('Open'),
        ),
        if (_admin == true)
          PopupMenuItem(
            value: () => unawaited(
              uploadDeviceBooks(context, widget.device, widget.session, [book]),
            ),
            child: const Text('Add to library'),
          ),
        PopupMenuItem(
          value: () => unawaited(_remove(book)),
          child: const Text('Remove from this device'),
        ),
      ],
    );
    if (mounted) action?.call();
  }

  @override
  Widget build(BuildContext context) {
    final gutter = pageGutter(context);
    final signedIn = widget.session.authenticated;
    final c = context.colors;
    return Scaffold(
      body: SafeArea(
        child: FutureBuilder(
          future: _opening,
          builder: (context, opened) => ListenableBuilder(
            listenable: widget.device,
            builder: (context, _) {
              final books = widget.device.books;
              return CustomScrollView(
                slivers: [
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(gutter, 24, gutter, 20),
                    sliver: SliverList.list(
                      children: [
                        Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: TextButton.icon(
                            icon: const Icon(Icons.chevron_left, size: 20),
                            onPressed: () => Navigator.of(context).maybePop(),
                            label: const Text('Back'),
                          ),
                        ),
                        Text(
                          'On this device',
                          style: Theme.of(context).textTheme.displayLarge,
                        ),
                        const SizedBox(height: 8),
                        Text(
                          switch (_admin) {
                            _ when !signedIn => 'Your place, highlights and notes in these books stay on this device.',
                            true => 'These books aren’t in your library. Add them, and your place, highlights and notes go with them.',
                            false => 'These books aren’t in your library. Only an administrator can add books to the server, so they stay on this device.',
                            null => '',
                          },
                          key: const ValueKey('where these are'),
                          style: TextStyle(color: c.textSecondary),
                        ),
                        const SizedBox(height: 16),
                        Wrap(
                          spacing: 10,
                          runSpacing: 10,
                          children: [
                            PillButton.primary(
                              label: 'Open a book',
                              onPressed: () => chooseAndOpen(
                                context,
                                widget.device,
                                widget.session,
                              ),
                            ),
                            if (_admin == true && books.length > 1)
                              PillButton.secondary(
                                label: 'Add all to library',
                                onPressed: () => uploadDeviceBooks(
                                  context,
                                  widget.device,
                                  widget.session,
                                  books,
                                ),
                              ),
                          ],
                        ),
                        if (books.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 12),
                            child: Text(
                              'Hold a book for more to do with it.',
                              style: PaperText.caption.copyWith(
                                color: c.textTertiary,
                              ),
                            ),
                          ),
                        if (opened.hasError)
                          const Padding(
                            padding: EdgeInsets.only(top: 16),
                            child: InlineError(
                              message:
                                  'The books on this device could not be read.',
                            ),
                          ),
                        if (opened.connectionState == ConnectionState.done &&
                            !opened.hasError &&
                            books.isEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 24),
                            child: Text(
                              'Nothing here yet. Open an EPUB, PDF, CBZ or CBR file.',
                              style: TextStyle(color: c.textSecondary),
                            ),
                          ),
                      ],
                    ),
                  ),
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(gutter, 0, gutter, 32),
                    sliver: SliverLayoutBuilder(
                      builder: (context, constraints) => SliverGrid.builder(
                        gridDelegate: shelfGrid(
                          constraints.crossAxisExtent,
                          cover: MediaQuery.sizeOf(context).width >= 600
                              ? 170
                              : 110,
                          spacing: 16,
                          below: titleHeight(context),
                        ),
                        itemCount: books.length,
                        itemBuilder: (context, index) {
                          final book = books[index];
                          return Builder(
                            builder: (tile) => ShelfTile.book(
                              widget.device,
                              book,
                              layout: ShelfLayout.titles,
                              onTap: (_) => unawaited(
                                readBook(context, widget.device, book),
                              ),
                              onLongPress: () {
                                final box =
                                    tile.findRenderObject()! as RenderBox;
                                unawaited(
                                  _menu(
                                    book,
                                    box.localToGlobal(
                                      box.size.center(Offset.zero),
                                    ),
                                  ),
                                );
                              },
                              onMenu: (at) => unawaited(_menu(book, at)),
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

/// On the library's home page after signing in: the books read here before
/// can go to the server (B11.3). Shown until it's done or put away.
class DeviceBooksOffer extends StatefulWidget {
  const DeviceBooksOffer({
    super.key,
    required this.device,
    required this.session,
  });
  final DeviceLibrary device;
  final Session session;

  @override
  State<DeviceBooksOffer> createState() => _DeviceBooksOfferState();
}

class _DeviceBooksOfferState extends State<DeviceBooksOffer> {
  static const _key = 'deviceBooks.offered';
  bool _admin = false;

  /// The books it was put away for; another one brings it back.
  Set<String>? _dismissed;

  @override
  void initState() {
    super.initState();
    unawaited(_load().catchError((Object _) {}));
  }

  Future<void> _load() async {
    await widget.device.open();
    if (widget.device.books.isEmpty) return;
    final saved = await widget.session.local.setting(
      widget.session.account,
      _key,
    );
    final admin = await mayUpload(widget.session);
    if (!mounted) return;
    setState(() {
      _admin = admin;
      _dismissed = {...?saved?.split(',')};
    });
  }

  Future<void> _dismiss() async {
    final ids = {for (final book in widget.device.books) book.id};
    setState(() => _dismissed = ids);
    await widget.session.local.setSetting(
      widget.session.account,
      _key,
      ids.join(','),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.device,
    builder: (context, _) {
      final books = widget.device.books;
      final dismissed = _dismissed;
      if (!_admin ||
          dismissed == null ||
          books.every((book) => dismissed.contains(book.id))) {
        return const SizedBox.shrink();
      }
      return Padding(
        padding: const EdgeInsets.only(bottom: 20),
        child: Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: context.colors.surface,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                books.length == 1
                    ? '“${books.single.title}” is only on this device. Add it to your library? Your place, highlights and notes go with it.'
                    : '${books.length} books are only on this device. Add them to your library? Your places, highlights and notes go with them.',
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                children: [
                  TextButton(
                    onPressed: () => uploadDeviceBooks(
                      context,
                      widget.device,
                      widget.session,
                      books,
                    ),
                    child: const Text('Add to library'),
                  ),
                  TextButton(
                    onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => DeviceShelfPage(
                          device: widget.device,
                          session: widget.session,
                        ),
                      ),
                    ),
                    child: const Text('See them'),
                  ),
                  TextButton(onPressed: _dismiss, child: const Text('Not now')),
                ],
              ),
            ],
          ),
        ),
      );
    },
  );
}
