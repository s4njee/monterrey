// Opens books other apps hand over, or the person chooses (backlog B11.2,
// B11.3): on this device, or into the server's library.
import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../data/api.dart';
import '../data/device_library.dart';
import '../data/incoming_files.dart';
import '../data/models.dart';
import '../data/session.dart';
import '../data/uploads.dart';
import '../theme/paper_theme.dart';
import '../ui/paper_widgets.dart';
import 'common.dart';
import 'device_shelf.dart';
import 'reader_page.dart';

/// Whether [session] may add books to its server; no when it can't be asked.
Future<bool> mayUpload(Session session) async {
  try {
    return await session.api?.mayUpload() ?? false;
  } on AppError {
    return false;
  }
}

Future<void> readBook(BuildContext context, Session session, Book book) =>
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ReaderPage(session: session, book: book),
      ),
    );

/// Opens the book with this [id], from this device or the server in use, at
/// its place.
Future<void> continueBook(
  BuildContext context,
  DeviceLibrary device,
  Session session,
  String id,
) async {
  await device.open();
  final here = device.books.where((book) => book.id == id).firstOrNull;
  final from = here == null ? session : device;
  final book =
      here ?? (session.authenticated ? await session.bookById(id) : null);
  if (!context.mounted) return;
  if (book == null) {
    return _say(
      context,
      session.authenticated
          ? 'This book could not be opened. It may have left the library, or '
                'your server can’t be reached.'
          : 'Sign in to go on reading this book.',
    );
  }
  // Meanwhile the library may have opened what was left open (B16.6): often
  // this book.
  if (ReaderPage.reading?.id == id) return;
  Navigator.of(context).popUntil((route) => route.isFirst);
  unawaited(
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ReaderPage(
          session: from,
          book: book,
          streamComic: book.comic && !from.downloaded(book),
        ),
      ),
    ),
  );
}

/// Shows the file picker and opens what's chosen on this device.
Future<void> chooseAndOpen(
  BuildContext context,
  DeviceLibrary device,
  Session session, {
  Future<List<IncomingFile>> Function() choose = chooseBookFiles,
}) async {
  final List<IncomingFile> files;
  try {
    files = await choose();
  } catch (_) {
    if (context.mounted) {
      await _say(context, 'Could not open the file list. Try again.');
    }
    return;
  }
  if (files.isEmpty || !context.mounted) return;
  await openFilesHere(context, device, session, files);
}

/// Takes in [files] from another app. Someone who may add books and shared or dropped
/// them is asked whether they go to the server; anything else opens here.
/// Completes once the book is open, not when it's closed.
Future<void> takeIncoming(
  BuildContext context,
  DeviceLibrary device,
  Session session,
  List<IncomingFile> files,
) async {
  if (files.isEmpty) {
    return _say(context, 'Could not read what was sent to Cafe.');
  }
  if (session.authenticated &&
      files.any((file) => file.shared) &&
      await mayUpload(session)) {
    if (!context.mounted) return;
    final choice = await showDialog<_Choice>(
      context: context,
      builder: (_) => _Ask(files: files),
    );
    if (choice == null) {
      for (final file in files) {
        unawaited(file.discard());
      }
      return;
    }
    if (!context.mounted) return;
    if (choice != _Choice.here) {
      final added = await showUploads(context, [
        for (final file in files)
          UploadJob(
            file.name,
            (onChange) => BookUpload(
              session.api!,
              File(file.path),
              file.name,
              onChange: onChange,
            ),
            (book) async {
              final detail = await session.detail(
                Book({'id': book.id, 'title': file.name, 'format': 'epub'}),
              );
              if (choice == _Choice.uploadAndKeep) {
                await session.queueDownload(detail);
              }
              return detail;
            },
          ),
      ]);
      for (final file in files) {
        unawaited(file.discard());
      }
      if (added != null && context.mounted) {
        unawaited(readBook(context, session, added));
      }
      return;
    }
  }
  if (context.mounted) await openFilesHere(context, device, session, files);
}

/// Puts [files] on this device's shelf, then opens the book, or the shelf when
/// there are several.
Future<void> openFilesHere(
  BuildContext context,
  DeviceLibrary device,
  Session session,
  List<IncomingFile> files,
) async {
  final navigator = Navigator.of(context, rootNavigator: true);
  unawaited(
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => PopScope(
        canPop: false,
        child: AlertDialog(
          content: Row(
            children: [
              const SizedBox.square(
                dimension: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Text(
                  files.length == 1
                      ? 'Opening ${files.single.name}…'
                      : 'Opening ${files.length} books…',
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
  final opened = <Book>[];
  final refused = <String>[];
  try {
    if (session.authenticated) await device.adoptLook(session);
    for (final file in files) {
      try {
        opened.add(await device.add(file.path, file.name));
      } catch (error) {
        final why = errorMessage(error, 'This file could not be opened.');
        refused.add(files.length == 1 ? why : '${file.name}: $why');
      }
      unawaited(file.discard());
    }
  } catch (_) {
    refused.add('The books on this device could not be read. Try again.');
  } finally {
    navigator.pop();
  }
  if (!context.mounted) return;
  if (refused.isNotEmpty) await _say(context, refused.join('\n\n'));
  if (!context.mounted || opened.isEmpty) return;
  if (opened.length == 1) {
    unawaited(readBook(context, device, opened.single));
  } else {
    unawaited(
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => DeviceShelfPage(device: device, session: session),
        ),
      ),
    );
  }
}

Future<void> _say(BuildContext context, String message) => showDialog<void>(
  context: context,
  builder: (context) => AlertDialog(
    content: SingleChildScrollView(child: Text(message)),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('OK'),
      ),
    ],
  ),
);

enum _Choice { here, upload, uploadAndKeep }

class _Ask extends StatefulWidget {
  const _Ask({required this.files});
  final List<IncomingFile> files;

  @override
  State<_Ask> createState() => _AskState();
}

class _AskState extends State<_Ask> {
  bool _keep = true;

  @override
  Widget build(BuildContext context) {
    final one = widget.files.length == 1;
    return AlertDialog(
      scrollable: true,
      title: Text(one ? 'Add this book?' : 'Add these books?'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(one ? widget.files.single.name : '${widget.files.length} files'),
          const SizedBox(height: 8),
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            title: const Text('Download to this device too'),
            value: _keep,
            onChanged: (value) => setState(() => _keep = value ?? false),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context, _Choice.here),
          child: const Text('Only open here'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(
            context,
            _keep ? _Choice.uploadAndKeep : _Choice.upload,
          ),
          child: const Text('Add to library'),
        ),
      ],
    );
  }
}

/// A file to send, and what's done with the book it became.
class UploadJob {
  const UploadJob(this.title, this.start, this.done);
  final String title;
  final BookUpload Function(void Function(double, UploadPhase) onChange) start;
  final Future<Book> Function(Uploaded) done;
}

/// The uploads on the screen, for whoever would clear it: null when none are.
Future<void>? uploadsShown;

/// Sends [jobs] one after another. Returns the book to open, if asked to.
Future<Book?> showUploads(BuildContext context, List<UploadJob> jobs) {
  final shown = showDialog<Book>(
    context: context,
    barrierDismissible: false,
    builder: (_) => PopScope(canPop: false, child: _Uploads(jobs: jobs)),
  );
  uploadsShown = shown;
  return shown.whenComplete(() => uploadsShown = null);
}

class _Uploads extends StatefulWidget {
  const _Uploads({required this.jobs});
  final List<UploadJob> jobs;

  @override
  State<_Uploads> createState() => _UploadsState();
}

class _UploadsState extends State<_Uploads> {
  late List<UploadJob> _left = widget.jobs;
  final _failed = <(UploadJob, String)>[];
  final _added = <Book>[];
  var _existed = 0;
  BookUpload? _upload;
  UploadJob? _job;
  double _progress = 0;
  UploadPhase _phase = UploadPhase.sending;

  bool get _busy => _job != null;

  @override
  void initState() {
    super.initState();
    unawaited(_run());
  }

  Future<void> _run() async {
    final jobs = _left;
    _left = const [];
    _failed.clear();
    for (final job in jobs) {
      if (!mounted) return;
      setState(() {
        _job = job;
        _progress = 0;
        _phase = UploadPhase.sending;
      });
      try {
        final upload = _upload = job.start((progress, phase) {
          if (!mounted) return;
          setState(() {
            _progress = progress;
            _phase = phase;
          });
        });
        final book = await upload.run();
        if (book.existed) _existed++;
        _added.add(await job.done(book));
      } on UploadCancelled {
        return;
      } catch (error) {
        _failed.add((
          job,
          errorMessage(error, 'This book could not be added. Try again.'),
        ));
      }
    }
    if (mounted) setState(() => _job = null);
  }

  @override
  void dispose() {
    if (_busy) _upload?.cancel();
    super.dispose();
  }

  void _cancel() {
    _upload?.cancel();
    Navigator.pop(context);
  }

  String get _summary {
    final count = _added.length;
    if (count == 0) return '';
    if (_existed == count) {
      return count == 1
          ? 'This book was in your library already.'
          : 'These books were in your library already.';
    }
    return count == 1
        ? 'Added “${_added.single.title}” to your library.'
        : 'Added $count books to your library.';
  }

  @override
  Widget build(BuildContext context) {
    final total = widget.jobs.length;
    final at = _added.length + _failed.length + 1;
    return AlertDialog(
      title: Text(
        _busy
            ? (total == 1 ? 'Adding book' : 'Adding book $at of $total')
            : _failed.isEmpty
            ? 'Done'
            : 'Some books were not added',
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (_job case final job?) ...[
              Text(job.title, maxLines: 2, overflow: TextOverflow.ellipsis),
              const SizedBox(height: 12),
              PaperProgressBar(value: _progress),
              const SizedBox(height: 8),
              Semantics(
                liveRegion: true,
                child: Text(
                  switch (_phase) {
                    UploadPhase.sending => '${(_progress * 100).floor()}%',
                    UploadPhase.waiting => 'Waiting for the connection…',
                    UploadPhase.adding => 'Checking the book…',
                  },
                  style: PaperText.caption.copyWith(
                    color: context.colors.textSecondary,
                  ),
                ),
              ),
            ] else ...[
              if (_summary.isNotEmpty) Text(_summary),
              for (final (job, why) in _failed)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text('${job.title}: $why'),
                ),
            ],
          ],
        ),
      ),
      actions: [
        if (_busy)
          TextButton(onPressed: _cancel, child: const Text('Cancel'))
        else ...[
          if (_failed.isNotEmpty)
            TextButton(
              onPressed: () {
                _left = [for (final (job, _) in _failed) job];
                unawaited(_run());
              },
              child: const Text('Try again'),
            ),
          if (total == 1 && _added.length == 1)
            TextButton(
              onPressed: () => Navigator.pop(context, _added.single),
              child: const Text('Open book'),
            ),
          FilledButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Done'),
          ),
        ],
      ],
    );
  }
}
