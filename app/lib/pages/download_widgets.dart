// A book in the download queue (backlog A1.6): its state, progress, and Pause,
// Resume or Try again, and Cancel. Used on the book page and in Settings.
import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../data/downloads.dart';
import '../data/keep_ready.dart';
import '../data/models.dart';
import '../data/session.dart';
import '../theme/paper_theme.dart';
import 'common.dart';

String downloadStatus(DownloadItem item) {
  final percent = item.progress >= 0
      ? ' · ${(item.progress * 100).round()}%'
      : '';
  final size = item.size > 0 ? ' of ${sizeLabel(item.size)}' : '';
  return switch (item.state) {
    DownloadState.queued =>
      item.wifiOnly ? 'Waiting for Wi-Fi to download' : 'Waiting to download',
    DownloadState.downloading => 'Downloading$percent$size',
    DownloadState.paused => 'Paused$percent',
    DownloadState.failed => item.error ?? 'The download stopped.',
  };
}

class DownloadControls extends StatelessWidget {
  const DownloadControls({
    super.key,
    required this.session,
    required this.item,
    this.showTitle = false,
  });
  final Session session;
  final DownloadItem item;
  final bool showTitle;

  Future<void> _run(
    BuildContext context,
    Future<void> Function() action,
  ) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await action();
    } catch (error) {
      messenger.showSnackBar(
        SnackBar(content: Text(errorMessage(error, 'Try again.'))),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final stopped =
        item.state == DownloadState.paused ||
        item.state == DownloadState.failed;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (showTitle)
          Text(item.title, maxLines: 2, overflow: TextOverflow.ellipsis),
        Text(
          downloadStatus(item),
          style: PaperText.caption.copyWith(
            color: item.state == DownloadState.failed
                ? c.accent
                : c.textTertiary,
          ),
        ),
        if (item.state != DownloadState.failed) ...[
          const SizedBox(height: 6),
          LinearProgressIndicator(
            value: item.progress >= 0 || stopped
                ? item.progress.clamp(0, 1)
                : null,
            semanticsLabel: 'Download of ${item.title}',
          ),
        ],
        Wrap(
          spacing: 4,
          children: [
            if (stopped)
              TextButton(
                onPressed: () => unawaited(
                  _run(context, () => session.resumeDownload(item)),
                ),
                child: Text(
                  item.state == DownloadState.failed ? 'Try again' : 'Resume',
                ),
              )
            else
              TextButton(
                onPressed: () =>
                    unawaited(_run(context, () => session.pauseDownload(item))),
                child: const Text('Pause'),
              ),
            TextButton(
              onPressed: () =>
                  unawaited(_run(context, () => session.cancelDownload(item))),
              child: const Text('Cancel'),
            ),
          ],
        ),
      ],
    );
  }
}

/// Turns "Keep the next few ready" on or off for a series, list, collection or
/// shelf (B12.4).
class KeepReadyChip extends StatelessWidget {
  const KeepReadyChip({super.key, required this.session, required this.source});

  final Session session;
  final ReadySource source;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: session,
    builder: (context, _) => FilterChip(
      label: const Text('Keep the next few ready', softWrap: true, maxLines: 3),
      tooltip:
          'Downloads the next $readyCount unread books on Wi-Fi as you finish '
          'others.',
      selected: session.keepsReady(source),
      onSelected: (keep) => unawaited(session.setKeepsReady(source, keep)),
    ),
  );
}
