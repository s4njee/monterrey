import 'dart:async';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../data/api.dart';
import '../data/manga.dart';
import '../data/session.dart';
import '../reader/lookup.dart';
import '../theme/paper_theme.dart';
import '../ui/book_cover.dart';
import 'book_page.dart';
import 'common.dart';

/// Manga that publishers let anyone read free, on their own sites, and free
/// comics the server can download (backlog B9.6). As on the web.
class MangaPage extends StatefulWidget {
  const MangaPage({super.key, required this.session});
  final Session session;

  @override
  State<MangaPage> createState() => _MangaPageState();
}

/// Issues shown of a series before "Show all".
const _firstIssues = 6;

class _MangaPageState extends State<MangaPage> {
  MonterreyApi? get _api => widget.session.api;
  MangaListing? _manga;
  FreeListing? _comics;
  String? _mangaError;
  String? _comicsError;

  /// What went wrong last with one shelf, series or comic.
  (Object, String)? _problem;
  final _asked = <Object>{};
  final _whole = <String>{};
  final _covers = <String, Future<Uint8List?>>{};
  String _query = '';
  Timer? _again;

  @override
  void initState() {
    super.initState();
    unawaited(_loadManga());
    unawaited(_loadComics());
  }

  @override
  void dispose() {
    _again?.cancel();
    super.dispose();
  }

  static const _offline =
      'This list comes from your server, which can’t be reached now.';

  Future<void> _loadManga() async {
    setState(() => _mangaError = null);
    try {
      final found = await (_api ?? (throw const AppError(_offline))).manga();
      if (mounted) setState(() => _manga = found);
    } catch (error) {
      if (mounted) setState(() => _mangaError = _why(error));
    }
  }

  Future<void> _loadComics() async {
    setState(() => _comicsError = null);
    try {
      final found = await (_api ?? (throw const AppError(_offline)))
          .freeComics();
      if (mounted) _show(found);
    } catch (error) {
      if (mounted) setState(() => _comicsError = _why(error));
    }
  }

  static String _why(Object error) => switch (error) {
    AppError(status: 404) => 'This server is an older version, without this list. Update it to see it here.',
    _ => errorMessage(error, 'Could not load the list.'),
  };

  void _show(FreeListing found) {
    setState(() => _comics = found);
    // A download runs on the server; ask again until it's done.
    _again?.cancel();
    if (found.shelves.any((s) => s.items.any((i) => i.downloading))) {
      _again = Timer(
        const Duration(seconds: 2),
        () => unawaited(_loadComics()),
      );
    }
  }

  /// Does what a button of [what] asks for, once at a time.
  Future<void> _act(
    Object what,
    Future<void> Function(MonterreyApi api) ask,
  ) async {
    if (!_asked.add(what)) return;
    setState(() => _problem = null);
    try {
      await ask(_api ?? (throw const AppError(_offline)));
    } catch (error) {
      _problem = (
        what,
        switch (error) {
          AppError(status: 429) =>
            'Several comics are downloading. Try again when one finishes.',
          AppError(status: 502) =>
            'The site that offers this couldn’t be reached. Try again later.',
          AppError(status: 507) => 'The server is short of disk space.',
          _ => errorMessage(error, 'That didn’t work. Try again.'),
        },
      );
    } finally {
      _asked.remove(what);
      if (mounted) setState(() {});
    }
  }

  void _browse(Object what, String url) => unawaited(
    openInBrowser(url).catchError((Object _) {
      if (mounted) {
        setState(() => _problem = (what, 'No browser could open that page.'));
      }
    }),
  );

  Future<void> _openBook(Object what, String id) async {
    final book = await widget.session.bookById(id);
    if (!mounted) return;
    if (book == null) {
      setState(
        () => _problem = (what, 'That comic couldn’t be opened. Try again.'),
      );
      return;
    }
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => BookPage(session: widget.session, summary: book),
      ),
    );
    if (mounted) unawaited(_loadComics());
  }

  bool _matches(Iterable<String> texts) {
    final term = _query.trim().toLowerCase();
    return term.isEmpty || texts.any((t) => t.toLowerCase().contains(term));
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final manga = _manga;
    final comics = _comics;
    final rows = <Widget Function()>[
      () => Padding(
        padding: const EdgeInsets.only(bottom: 16),
        child: Text(
          'Comics to keep, then manga and webtoons their publishers let you '
          'read free on their own sites.',
          style: PaperText.meta.copyWith(color: c.textSecondary),
        ),
      ),
      () => TextField(
        decoration: const InputDecoration(
          hintText: 'Find a series',
          prefixIcon: Icon(Icons.search),
        ),
        onChanged: (value) => setState(() => _query = value),
      ),
      if (comics == null && _comicsError == null ||
          manga == null && _mangaError == null)
        () => const Padding(
          padding: EdgeInsets.all(24),
          child: Center(child: CircularProgressIndicator()),
        ),
      if (_comicsError case final String error when comics == null)
        () => InlineError(message: error, onRetry: _loadComics),
      if (comics != null) ..._comicRows(comics),
      if (_mangaError case final String error
          when manga == null && error != _comicsError)
        () => InlineError(message: error, onRetry: _loadManga),
      if (manga != null) ..._mangaRows(manga),
    ];
    return Scaffold(
      appBar: AppBar(title: const Text('Manga and comics')),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: ListView.builder(
              padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
              itemCount: rows.length,
              itemBuilder: (context, index) => rows[index](),
            ),
          ),
        ),
      ),
    );
  }

  Iterable<Widget Function()> _comicRows(FreeListing listing) sync* {
    for (final shelf in listing.shelves) {
      final matches = [
        for (final item in shelf.items)
          if (_matches([shelf.title, item.title, item.author])) item,
      ];
      if (matches.isEmpty && (_query.trim().isNotEmpty || !shelf.unavailable)) {
        continue;
      }
      final all =
          !shelf.followable ||
          _query.trim().isNotEmpty ||
          _whole.contains(shelf.id);
      final shown = [
        for (final (index, item) in matches.indexed)
          if (all || index < _firstIssues || item.isNew) item,
      ];
      final fresh = shelf.items.where((item) => item.isNew).length;
      yield () => _heading(
        shelf.title,
        shelf.about,
        shelf.id,
        links: [
          ('Licence: ${shelf.licence}', shelf.licenceUrl),
          (shelf.source, shelf.page),
        ],
        note: !shelf.unavailable
            ? null
            : shelf.items.isEmpty
            ? 'The list of issues couldn’t be loaded. Try again later.'
            : 'Couldn’t check for new issues.',
        actions: [
          if (shelf.followable)
            _follow(
              shelf.title,
              shelf.followed,
              () => _act(
                shelf.id,
                (api) async =>
                    _show(await api.followComics(shelf.id, !shelf.followed)),
              ),
            ),
          if (fresh > 0)
            TextButton(
              onPressed: () => _act(
                shelf.id,
                (api) async => _show(await api.followComics(shelf.id, true)),
              ),
              child: const Text('Mark new issues as seen'),
            ),
        ],
      );
      for (final item in shown) {
        yield () => _row(
          key: item.id,
          title: item.number == null
              ? item.title
              : '${item.number}. ${item.title}',
          cover: '/api/comics/cover/${Uri.encodeComponent(item.id)}',
          lines: [
            item.author,
            [
              if (item.year != null) '${item.year}',
              shelf.licence,
              if (item.size case final int size)
                '${(size / 1e6).round().clamp(1, 9999)} MB',
            ].join(' · '),
            if (item.isNew) 'New issue',
          ],
          error: item.error,
          actions: [
            if (item.bookId case final String id)
              OutlinedButton(
                onPressed: () => _openBook(item.id, id),
                child: const Text('Open'),
              )
            else if (listing.canDownload)
              OutlinedButton(
                onPressed: item.downloading || _asked.contains(item.id)
                    ? null
                    : () => _act(item.id, (api) async {
                        await api.downloadComic(item.id);
                        final found = await api.freeComics();
                        if (mounted) _show(found);
                      }),
                child: Text(
                  item.downloading
                      ? 'Downloading…'
                      : item.error != null
                      ? 'Try again'
                      : 'Download',
                ),
              ),
          ],
        );
      }
      if (shown.length < matches.length) {
        yield () => Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton(
            onPressed: () => setState(() => _whole.add(shelf.id)),
            child: Text('Show all ${matches.length} issues'),
          ),
        );
      }
    }
    if (!listing.canDownload && _query.trim().isEmpty) {
      yield () => Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Text(
          'Someone who manages this server can download these for everyone.',
          style: PaperText.meta.copyWith(color: context.colors.textSecondary),
        ),
      );
    }
  }

  Iterable<Widget Function()> _mangaRows(MangaListing listing) sync* {
    yield () => Padding(
      padding: const EdgeInsets.only(top: 24),
      child: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 12,
        children: [
          const Text('Your country'),
          DropdownButton<String>(
            value: listing.country,
            onChanged: (code) {
              if (code == null) return;
              unawaited(
                _act('country', (api) async {
                  final found = await api.setMangaCountry(code);
                  if (mounted) setState(() => _manga = found);
                }),
              );
            },
            items: [
              const DropdownMenuItem(
                value: '',
                child: Text('Show every service'),
              ),
              for (final code in {
                ...listing.countries,
                'ZZ',
                if (listing.country.isNotEmpty) listing.country,
              })
                DropdownMenuItem(value: code, child: Text(countryName(code))),
            ],
          ),
          _problemOf('country'),
        ],
      ),
    );
    final byId = {for (final s in listing.series) s.id: s};
    final shelves = [
      (
        name: 'Following',
        about: '',
        service: null as String?,
        series: [
          for (final id in listing.follows)
            if (byId[id] case final MangaSeries s) s,
        ],
      ),
      for (final service in listing.services)
        (
          name: service.name,
          about: service.about,
          service: service.name,
          series: [
            for (final s in listing.series)
              if (s.links.containsKey(service.name)) s,
          ],
        ),
    ];
    for (final shelf in shelves) {
      final series = [
        for (final s in shelf.series)
          if (_matches([s.title, s.publisher])) s,
      ];
      if (series.isEmpty) continue;
      yield () => _heading(shelf.name, shelf.about, 'shelf:${shelf.name}');
      for (final s in series) {
        final key = '${shelf.name}:${s.id}';
        yield () => _row(
          key: key,
          title: s.title,
          cover: '/api/manga/cover/${s.id}',
          lines: [s.publisher],
          actions: [
            for (final MapEntry(key: service, value: url) in s.links.entries)
              if (shelf.service == null || service == shelf.service)
                OutlinedButton(
                  onPressed: () => _browse(key, url),
                  child: Text('Read free on $service'),
                ),
            _follow(
              s.title,
              s.followed,
              () => _act(key, (api) async {
                final found = await api.followManga(s.id, !s.followed);
                if (mounted) setState(() => _manga = found);
              }),
            ),
          ],
        );
      }
    }
    yield () => Padding(
      padding: const EdgeInsets.only(top: 24),
      child: Text(
        'Manga covers from AniList. Each publisher decides which chapters are '
        'free and where, and can change it.',
        style: PaperText.meta.copyWith(color: context.colors.textSecondary),
      ),
    );
  }

  Widget _follow(String title, bool followed, VoidCallback change) =>
      TextButton.icon(
        onPressed: change,
        icon: Icon(followed ? Icons.check : Icons.add, size: 18),
        label: Text(
          followed ? 'Following' : 'Follow',
          semanticsLabel: followed ? 'Following $title' : 'Follow $title',
        ),
      );

  Widget _problemOf(Object what, [String? other]) {
    final text = _problem?.$1 == what ? _problem!.$2 : other;
    return text == null
        ? const SizedBox.shrink()
        : Semantics(
            liveRegion: true,
            child: Text(
              text,
              style: PaperText.meta.copyWith(
                color: Theme.of(context).colorScheme.error,
              ),
            ),
          );
  }

  Widget _heading(
    String title,
    String about,
    Object what, {
    List<(String, String)> links = const [],
    List<Widget> actions = const [],
    String? note,
  }) {
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.only(top: 28, bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(
            header: true,
            child: Text(title, style: Theme.of(context).textTheme.titleLarge),
          ),
          if (about.isNotEmpty)
            Text(about, style: PaperText.meta.copyWith(color: c.textSecondary)),
          if (links.isNotEmpty || actions.isNotEmpty)
            Wrap(
              spacing: 8,
              children: [
                for (final (label, url) in links)
                  TextButton.icon(
                    onPressed: () => _browse(what, url),
                    iconAlignment: IconAlignment.end,
                    icon: const Icon(Icons.open_in_new, size: 14),
                    label: Text(label),
                  ),
                ...actions,
              ],
            ),
          if (note != null) Text(note, style: PaperText.meta),
          _problemOf(what),
        ],
      ),
    );
  }

  Widget _row({
    required String key,
    required String title,
    required String cover,
    required List<String> lines,
    required List<Widget> actions,
    String? error,
  }) {
    final c = context.colors;
    return Padding(
      key: ValueKey(key),
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ExcludeSemantics(
            child: SizedBox(
              width: 72,
              child: FutureBuilder(
                future: _covers[cover] ??= _cover(cover),
                builder: (context, found) => BookCover(
                  title: title,
                  image: found.data == null ? null : MemoryImage(found.data!),
                ),
              ),
            ),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: Theme.of(context).textTheme.titleMedium),
                for (final line in lines)
                  if (line.isNotEmpty)
                    Text(
                      line,
                      style: PaperText.meta.copyWith(color: c.textSecondary),
                    ),
                const SizedBox(height: 6),
                Wrap(spacing: 8, children: actions),
                _problemOf(key, error),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Null when its site is down: the row keeps the title's own cover.
  Future<Uint8List?> _cover(String path) async {
    try {
      return await _api?.bytes(path);
    } catch (_) {
      return null;
    }
  }
}
