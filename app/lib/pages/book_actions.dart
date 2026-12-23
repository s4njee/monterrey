import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../data/models.dart';
import '../data/session.dart';
import 'choose_books.dart';
import 'common.dart';
import 'send_to_kindle.dart';

/// What a book's menu offers: on its own page, and with a secondary click on
/// its cover (B5.4).
enum BookAction {
  want,
  reading,
  finished,
  stopped,
  collection,
  list,
  download,
  next,
  remove,
  kindle,
  private,
  info,
}

List<PopupMenuEntry<BookAction>> bookMenu(Session session, Book book) => [
  const PopupMenuItem(
    value: BookAction.want,
    child: Text('Mark as want to read'),
  ),
  const PopupMenuItem(
    value: BookAction.reading,
    child: Text('Mark as reading'),
  ),
  const PopupMenuItem(
    value: BookAction.finished,
    child: Text('Mark as finished'),
  ),
  // Off Continue, without calling it finished (B10.8).
  const PopupMenuItem(
    value: BookAction.stopped,
    child: Text('Mark as stopped reading'),
  ),
  const PopupMenuItem(
    value: BookAction.collection,
    child: Text('Add to collection'),
  ),
  const PopupMenuItem(
    value: BookAction.list,
    child: Text('Add to reading list'),
  ),
  if (session.downloaded(book))
    const PopupMenuItem(
      value: BookAction.remove,
      child: Text('Remove download'),
    )
  else if (session.mayDownload &&
      session.downloads.item(session.account, book) == null)
    const PopupMenuItem(value: BookAction.download, child: Text('Download')),
  if (session.mayDownload && book.series.isNotEmpty && book.seriesIndex != null)
    const PopupMenuItem(
      value: BookAction.next,
      child: Text('Download next 3 in series'),
    ),
  if (session.sendsToKindle &&
      session.api != null &&
      (book.format == 'epub' || book.format == 'pdf'))
    const PopupMenuItem(
      value: BookAction.kindle,
      child: Text('Send to Kindle'),
    ),
  if (session.private.on)
    PopupMenuItem(
      value: BookAction.private,
      child: Text(
        session.private.holds(book) ? 'Stop keeping private' : 'Make private',
      ),
    ),
  const PopupMenuItem(value: BookAction.info, child: Text('Book info')),
];

/// Opens [book]'s menu at [position] and does what's chosen; [changed] is
/// called when that changed the book.
Future<void> showBookMenu(
  BuildContext context,
  Session session,
  Book book,
  Offset position,
  VoidCallback changed,
) async {
  final overlay = Overlay.of(context).context.findRenderObject()! as RenderBox;
  final action = await showMenu<BookAction>(
    context: context,
    position: RelativeRect.fromSize(
      overlay.globalToLocal(position) & Size.zero,
      overlay.size,
    ),
    items: bookMenu(session, book),
  );
  if (action == null || !context.mounted) return;
  try {
    if (await runBookAction(context, session, book, action)) changed();
  } catch (error) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(errorMessage(error, 'Could not update this book.')),
      ),
    );
  }
}

/// Does [action]; whether it may have changed the book.
Future<bool> runBookAction(
  BuildContext context,
  Session session,
  Book book,
  BookAction action,
) async {
  switch (action) {
    case BookAction.want:
    case BookAction.reading:
    case BookAction.finished:
    case BookAction.stopped:
      await session.setStatus(book, action.name);
    case BookAction.download:
      // Joins the download queue; the row under the title shows how it goes.
      await session.queueDownload(book);
    case BookAction.next:
      final queued = await session.downloadNext(book);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(switch (queued) {
              0 => 'The next books are already downloaded, or finished.',
              1 => '1 book added to your downloads.',
              _ => '$queued books added to your downloads.',
            }),
          ),
        );
      }
    case BookAction.remove:
      await session.removeDownload(book);
    case BookAction.info:
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Book info'),
          content: Text(
            [
              book.file['name'],
              '${book.format.toUpperCase()} · ${sizeLabel(book.size)}',
              book.file['library'],
            ].nonNulls.join('\n'),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Close'),
            ),
          ],
        ),
      );
    case BookAction.private:
      await session.private.mark(!session.private.holds(book), books: [book]);
    case BookAction.collection:
      await addToCollection(context, session, [book]);
    case BookAction.list:
      await addToList(context, session, [book]);
    case BookAction.kindle:
      await sendToKindle(context, session.api!, book);
  }
  return !const {
    BookAction.info,
    BookAction.list,
    BookAction.kindle,
  }.contains(action);
}
