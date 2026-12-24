// Sending a series' finished volumes to AniList (backlog B12.8). The server
// does the sending; the reader connects their account there on the web.
import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../data/api.dart';
import '../data/models.dart';
import '../theme/paper_theme.dart';
import 'common.dart';

Json? _tracked(Json tracker, String id) => (tracker['series'] as List)
    .cast<Json>()
    .where((s) => s['seriesId'] == id)
    .firstOrNull;

/// Whether the series [id] is sent.
bool tracks(Json tracker, String id) => _tracked(tracker, id) != null;

/// What was sent of a series, or what's happening instead. The same words as
/// the web's `sentText`.
String sentText(Json series, String Function(DateTime) day) {
  final error = series['error'] as String;
  if (error.isNotEmpty) return error;
  final last = [
    if (series['volumes'] case final int n when n > 0) 'volume $n',
    if (series['chapters'] case final int n when n > 0) 'chapter $n',
  ].join(' and ');
  if (last.isNotEmpty) {
    final at = (series['sentAt'] as int) * 1000;
    return 'AniList has $last, '
        'since ${day(DateTime.fromMillisecondsSinceEpoch(at))}.';
  }
  return series['due'] == 0
      ? 'Nothing finished yet.'
      : 'Sending what you’ve finished…';
}

/// Shows where the series [id] is sent, or finds where to send it.
Future<void> showTracker(
  BuildContext context,
  MonterreyApi api,
  Json tracker, {
  required String id,
  required String name,
  required ValueChanged<Json> onChanged,
}) => showDialog<void>(
  context: context,
  builder: (_) => _TrackSeries(
    api: api,
    tracker: tracker,
    id: id,
    name: name,
    onChanged: onChanged,
  ),
);

class _TrackSeries extends StatefulWidget {
  const _TrackSeries({
    required this.api,
    required this.tracker,
    required this.id,
    required this.name,
    required this.onChanged,
  });
  final MonterreyApi api;
  final Json tracker;
  final String id;
  final String name;
  final ValueChanged<Json> onChanged;

  @override
  State<_TrackSeries> createState() => _TrackSeriesState();
}

class _TrackSeriesState extends State<_TrackSeries> {
  late final _query = TextEditingController(text: widget.name);
  List<Json>? _found;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() act) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await act();
    } catch (error) {
      _error = errorMessage(error, 'AniList could not be asked. Try again.');
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _search() => _run(() async {
    final name = _query.text.trim();
    if (name.isNotEmpty) _found = await widget.api.searchTracker(name);
  });

  Future<void> _track(int? media) => _run(() async {
    widget.onChanged(await widget.api.trackSeries(widget.id, media));
    if (mounted) Navigator.pop(context);
  });

  @override
  Widget build(BuildContext context) {
    final tracked = _tracked(widget.tracker, widget.id);
    final refused = widget.tracker['refused'] == true;
    final small = PaperText.caption.copyWith(
      color: context.colors.textSecondary,
    );
    return AlertDialog(
      title: const Text('AniList'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (refused)
                const Text(
                  'AniList stopped accepting Cafe’s access. Connect again '
                  'under Account on the web.',
                )
              else if (tracked != null)
                Text(
                  'Finished volumes go to ${tracked['title']} on AniList. '
                  '${sentText(tracked, MaterialLocalizations.of(context).formatMediumDate)}',
                )
              else ...[
                Text(
                  'Cafe sends ${widget.tracker['name']} on AniList the number '
                  'of the last volume or chapter you finish in this series, '
                  'and whether you’re reading it or have completed it. What '
                  'you’ve finished already is sent too. Others may see it, '
                  'depending on your settings there.',
                  style: small,
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _query,
                  maxLength: 100,
                  textInputAction: TextInputAction.search,
                  decoration: InputDecoration(
                    labelText: 'Find it on AniList',
                    counterText: '',
                    suffixIcon: IconButton(
                      icon: const Icon(Icons.search),
                      tooltip: 'Search',
                      onPressed: _busy ? null : _search,
                    ),
                  ),
                  onSubmitted: _busy ? null : (_) => _search(),
                ),
                if (_found case final found?) ...[
                  if (found.isEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: Text(
                        'AniList has nothing by that name.',
                        style: small,
                      ),
                    ),
                  for (final match in found)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(match['title'] as String),
                      subtitle: Text(
                        [
                          if (match['year'] case final int year) '$year',
                          if (match['kind'] == 'NOVEL') 'Novel',
                          if (match['kind'] == 'ONE_SHOT') 'One-shot',
                        ].join(' · '),
                      ),
                      onTap: _busy ? null : () => _track(match['id'] as int),
                    ),
                ],
              ],
              if (_error case final error?)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(
                    error,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
      actions: [
        if (tracked != null)
          TextButton(
            onPressed: _busy ? null : () => _track(null),
            child: const Text('Stop sending'),
          ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Close'),
        ),
      ],
    );
  }
}
