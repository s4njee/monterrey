import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../data/dictionaries.dart';
import '../data/models.dart';
import '../data/session.dart';
import '../data/sync_client.dart';
import '../data/words.dart';
import '../reader/lookup.dart';
import '../theme/paper_theme.dart';
import '../ui/paper_widgets.dart';
import 'word_panel.dart';

/// Words you looked up (backlog B4.7): a list, flash cards, and a CSV for
/// Anki. Also where looking up and translating are set up (B4.6).
class WordsPage extends StatefulWidget {
  const WordsPage({super.key, required this.session});
  final Session session;

  @override
  State<WordsPage> createState() => _WordsPageState();
}

class _WordsPageState extends State<WordsPage> {
  Session get session => widget.session;
  final _titles = <String, String>{};

  /// The books asked about: one in a private library may be known only then.
  final _books = <String, Book>{};

  List<KeptWord> _kept() => [
    for (final word in session.words())
      if (_books[word.bookId] case final book
          when book == null || !session.private.hides(book))
        word,
  ];
  String _query = '';
  bool _exporting = false;

  @override
  void initState() {
    super.initState();
    session.syncUpdates.addListener(_reload);
    session.addListener(_reload);
    unawaited(_loadTitles());
  }

  @override
  void dispose() {
    session.syncUpdates.removeListener(_reload);
    session.removeListener(_reload);
    super.dispose();
  }

  void _reload() {
    if (!mounted) return;
    setState(() {});
    unawaited(_loadTitles());
  }

  Future<void> _loadTitles() async {
    final missing = {
      for (final w in session.words())
        if (!_titles.containsKey(w.bookId)) w.bookId,
    };
    for (final id in missing) {
      _titles[id] = '';
      final book = await session.bookById(id);
      if (!mounted) return;
      if (book == null) {
        _titles.remove(id); // offline: asked again at the next change
      } else {
        setState(() {
          _books[id] = book;
          _titles[id] = book.title;
        });
      }
    }
  }

  String _title(KeptWord w) => _titles[w.bookId] ?? '';

  Future<void> _export(BuildContext button, List<KeptWord> words) async {
    setState(() => _exporting = true);
    try {
      final dir = await getTemporaryDirectory();
      final file = File('${dir.path}/Cafe words.csv');
      await file.writeAsString(
        wordsCsv([for (final w in words) (w, _title(w))]),
        flush: true,
      );
      if (!mounted || !button.mounted) return;
      final box = button.findRenderObject();
      await SharePlus.instance.share(
        ShareParams(
          files: [XFile(file.path, mimeType: 'text/csv')],
          subject: 'Cafe words',
          sharePositionOrigin: box is RenderBox
              ? box.localToGlobal(Offset.zero) & box.size
              : null,
        ),
      );
    } catch (_) {
      _say('Could not export the words.');
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  void _say(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _forget(KeptWord word) async {
    try {
      await session.forgetWord(word);
      if (mounted) setState(() {});
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('“${word.word}” removed.'),
          action: SnackBarAction(
            label: 'Undo',
            onPressed: () =>
                unawaited(session.saveWord(word).then((_) => _reload())),
          ),
        ),
      );
    } catch (_) {
      _say('Could not remove that word.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final words = _kept();
    final now = SyncClient.now();
    final due = words.where((w) => w.due <= now).toList()
      ..sort((a, b) => a.due.compareTo(b.due));
    final q = _query.trim().toLowerCase();
    final shown = words
        .where(
          (w) =>
              q.isEmpty ||
              [
                w.word,
                w.meaning,
                w.sentence,
                _title(w),
              ].any((text) => text.toLowerCase().contains(q)),
        )
        .toList();
    return Scaffold(
      appBar: AppBar(
        title: const Text('Words'),
        actions: [
          if (words.isNotEmpty)
            Builder(
              builder: (button) => IconButton(
                icon: const Icon(Icons.ios_share),
                tooltip: 'Export for Anki (CSV)',
                onPressed: _exporting
                    ? null
                    : () => unawaited(_export(button, words)),
              ),
            ),
          const SizedBox(width: 12),
        ],
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
          children: [
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Keep words I look up'),
              subtitle: const Text(
                'On this device, with their sentence and book.',
              ),
              value: session.keepWords,
              onChanged: (on) => unawaited(session.setKeepWords(on)),
            ),
            if (!Platform.isIOS)
              SettingTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Translate with'),
                subtitle: const Text(
                  'Used when this device has no translator of its own.',
                ),
                trailing: DropdownButton<TranslateService?>(
                  value: session.translateService,
                  onChanged: (s) => unawaited(session.setTranslateService(s)),
                  items: [
                    const DropdownMenuItem(child: Text('Ask me first')),
                    for (final s in TranslateService.values)
                      DropdownMenuItem(value: s, child: Text(s.label)),
                  ],
                ),
              ),
            ListenableBuilder(
              listenable: Dictionaries.instance,
              builder: (context, _) {
                final kept = Dictionaries.instance.kept;
                return Text(
                  kept.isEmpty
                      ? 'No dictionaries on this device. An admin can add them on the server’s Admin page.'
                      : 'Dictionaries on this device: ${kept.map((d) => d.name).join(', ')}.',
                  style: PaperText.status.copyWith(color: c.textTertiary),
                );
              },
            ),
            const SizedBox(height: 16),
            if (words.isEmpty)
              Text(
                session.keepWords
                    ? 'Words you look up while reading show here.'
                    : 'Turn on keeping words, and the ones you look up while reading show here.',
                style: PaperText.meta.copyWith(color: c.textSecondary),
              )
            else ...[
              FilledButton(
                onPressed: due.isEmpty
                    ? null
                    : () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => WordCardsPage(
                            session: session,
                            words: due,
                            title: _title,
                          ),
                        ),
                      ),
                child: Text(switch (due.length) {
                  0 => 'Nothing to review yet',
                  1 => 'Review 1 word',
                  final n => 'Review $n words',
                }),
              ),
              const SizedBox(height: 12),
              TextField(
                decoration: const InputDecoration(
                  hintText: 'Search words',
                  prefixIcon: Icon(Icons.search),
                ),
                onChanged: (value) => setState(() => _query = value),
              ),
              const SizedBox(height: 8),
              if (shown.isEmpty) const Text('No words match.'),
              for (final w in shown)
                ExpansionTile(
                  key: ValueKey((w.bookId, w.id)),
                  tilePadding: EdgeInsets.zero,
                  shape: const Border(),
                  expandedCrossAxisAlignment: CrossAxisAlignment.start,
                  expandedAlignment: Alignment.centerLeft,
                  title: Text(w.word),
                  subtitle: Text(
                    [
                      w.sentence,
                      _title(w),
                    ].where((t) => t.isNotEmpty).join('\n'),
                    maxLines: 4,
                    overflow: TextOverflow.ellipsis,
                  ),
                  children: [
                    Text(
                      w.meaning.isEmpty
                          ? 'No meaning was kept with this word.'
                          : w.meaning,
                    ),
                    TextButton(
                      onPressed: () => unawaited(_forget(w)),
                      child: const Text('Remove'),
                    ),
                  ],
                ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Reviews [words] one card at a time. One not known comes round again.
class WordCardsPage extends StatefulWidget {
  const WordCardsPage({
    super.key,
    required this.session,
    required this.words,
    required this.title,
  });

  final Session session;
  final List<KeptWord> words;
  final String Function(KeptWord word) title;

  @override
  State<WordCardsPage> createState() => _WordCardsPageState();
}

class _WordCardsPageState extends State<WordCardsPage> {
  late final _queue = [...widget.words];
  bool _shown = false;
  bool _failed = false;

  void _show() {
    final word = _queue.first;
    if (word.meaning.isEmpty) {
      // Kept before a dictionary had it.
      _queue[0] = word.copyWith(
        meaning: meaningOf(Dictionaries.instance.lookUp(word.word)),
      );
    }
    setState(() => _shown = true);
  }

  void _answer(bool known) {
    final next = _queue
        .removeAt(0)
        .reviewed(known: known, now: SyncClient.now());
    if (!known) _queue.add(next);
    setState(() => _shown = false);
    unawaited(
      widget.session.saveWord(next).catchError((Object _) {
        if (mounted) setState(() => _failed = true);
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final text = Theme.of(context).textTheme;
    final word = _queue.firstOrNull;
    return Scaffold(
      appBar: AppBar(
        title: Text(switch (_queue.length) {
          0 => 'Review',
          1 => 'Last card',
          final n => '$n cards left',
        }),
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: word == null
                ? Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text('All done for now', style: text.headlineSmall),
                      const SizedBox(height: 16),
                      FilledButton(
                        onPressed: () => Navigator.pop(context),
                        child: const Text('Back to the list'),
                      ),
                    ],
                  )
                : Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      children: [
                        Expanded(
                          child: Center(
                            child: SingleChildScrollView(
                              child: Column(
                                children: [
                                  Text(
                                    word.word,
                                    style: text.displayLarge,
                                    textAlign: TextAlign.center,
                                  ),
                                  if (word.sentence.isNotEmpty) ...[
                                    const SizedBox(height: 12),
                                    Text(
                                      word.sentence,
                                      textAlign: TextAlign.center,
                                      style: TextStyle(color: c.textSecondary),
                                    ),
                                  ],
                                  if (_shown) ...[
                                    const SizedBox(height: 24),
                                    Text(
                                      word.meaning.isEmpty
                                          ? 'No meaning was kept with this word.'
                                          : word.meaning,
                                    ),
                                    const SizedBox(height: 12),
                                    Text(
                                      widget.title(word),
                                      style: PaperText.status.copyWith(
                                        color: c.textTertiary,
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                        ),
                        if (_failed)
                          const Text('An answer could not be saved.'),
                        const SizedBox(height: 12),
                        if (_shown)
                          Wrap(
                            spacing: 12,
                            children: [
                              OutlinedButton(
                                onPressed: () => _answer(false),
                                child: const Text('Didn’t know it'),
                              ),
                              FilledButton(
                                onPressed: () => _answer(true),
                                child: const Text('Knew it'),
                              ),
                            ],
                          )
                        else
                          FilledButton(
                            onPressed: _show,
                            child: const Text('Show meaning'),
                          ),
                      ],
                    ),
                  ),
          ),
        ),
      ),
    );
  }
}
