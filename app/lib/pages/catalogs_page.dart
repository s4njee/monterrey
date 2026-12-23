import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart' show DioException;
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

import '../data/api.dart';
import '../data/catalogs.dart';
import '../data/device_library.dart';
import '../data/incoming_files.dart';
import '../data/session.dart';
import '../data/streamed_comics.dart';
import '../theme/paper_theme.dart';
import '../ui/book_cover.dart';
import '../ui/paper_widgets.dart';
import 'book_page.dart';
import 'common.dart';
import 'open_books.dart';
import 'reader_page.dart';

/// Other servers' catalogs, read through this one (backlog B13.3). As on the web: an
/// admin adds one, and everyone browses it without its address or key.
class CatalogsPage extends StatefulWidget {
  const CatalogsPage({super.key, required this.session, this.device});
  final Session session;
  final DeviceLibrary? device;

  @override
  State<CatalogsPage> createState() => _CatalogsPageState();
}

const _offline = AppError(
  'Catalogs come through your server, which can’t be reached now.',
);

class _CatalogsPageState extends State<CatalogsPage> {
  CatalogListing? _listing;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() =>
      _change((api) => api.catalogs(), 'Could not load the catalogs.');

  Future<void> _change(
    Future<CatalogListing> Function(MonterreyApi api) ask,
    String failed,
  ) async {
    setState(() => _error = null);
    try {
      final found = await ask(widget.session.api ?? (throw _offline));
      if (mounted) setState(() => _listing = found);
    } catch (error) {
      if (mounted) setState(() => _error = errorMessage(error, failed));
    }
  }

  Future<void> _open(Catalog catalog) => Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => CatalogView(
        session: widget.session,
        device: widget.device,
        catalog: catalog,
      ),
    ),
  );

  Future<void> _add([CatalogSuggestion? suggestion]) async {
    final added = await showDialog<Catalog>(
      context: context,
      builder: (_) =>
          _AddCatalog(session: widget.session, suggestion: suggestion),
    );
    if (added == null || !mounted) return;
    unawaited(_load());
    await _open(added);
  }

  Future<void> _move(Catalog catalog) async {
    final moved = await showDialog<bool>(
      context: context,
      builder: (_) => _MoveCatalog(session: widget.session, catalog: catalog),
    );
    if (moved == true && mounted) await _load();
  }

  Future<void> _remove(Catalog catalog) async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Remove ${catalog.name}?'),
        content: const Text(
          'It’s removed for everyone on this server. Books added from it stay '
          'in the library.',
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
    if (sure != true || !mounted) return;
    await _change(
      (api) => api.removeCatalog(catalog.id),
      'The catalog couldn’t be removed.',
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final listing = _listing;
    final meta = PaperText.meta.copyWith(color: c.textSecondary);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Catalogs'),
        actions: [
          if (listing?.canAdd ?? false)
            IconButton(
              tooltip: 'Add a catalog',
              icon: const Icon(Icons.add),
              onPressed: _add,
            ),
        ],
      ),
      body: _Column(
        children: [
          Text(
            'Browse other book servers and online libraries through your '
            'server.',
            style: meta,
          ),
          const SizedBox(height: 12),
          if (_error case final String error)
            InlineError(message: error, onRetry: _load)
          else if (listing == null)
            const Padding(
              padding: EdgeInsets.all(24),
              child: Center(child: CircularProgressIndicator()),
            ),
          if (listing != null) ...[
            if (listing.catalogs.isEmpty)
              Text(
                listing.canAdd
                    ? 'No catalogs yet. Add your Kavita, Komga or Calibre '
                          'server, or an online library.'
                    : 'Someone who manages this server can add a catalog.',
              ),
            for (final catalog in listing.catalogs)
              ListTile(
                key: ValueKey(catalog.id),
                contentPadding: EdgeInsets.zero,
                title: Text(catalog.name),
                subtitle: catalog.address.isEmpty
                    ? null
                    : Text(
                        [
                          catalog.address,
                          if (catalog.user.isNotEmpty)
                            'signed in as ${catalog.user}',
                          if (!catalog.shared) 'only for admins',
                        ].join(' · '),
                      ),
                onTap: () => _open(catalog),
                trailing: listing.canAdd
                    ? PopupMenuButton<Future<void> Function()>(
                        tooltip: 'Change ${catalog.name}',
                        onSelected: (act) => unawaited(act()),
                        itemBuilder: (_) => [
                          PopupMenuItem(
                            value: () => _change(
                              (api) => api.updateCatalog(catalog.id, {
                                'shared': !catalog.shared,
                              }),
                              'The catalog couldn’t be changed.',
                            ),
                            child: Text(
                              catalog.shared
                                  ? 'Show only to admins'
                                  : 'Show to every reader',
                            ),
                          ),
                          PopupMenuItem(
                            value: () => _move(catalog),
                            child: const Text('Change address'),
                          ),
                          PopupMenuItem(
                            value: () => _remove(catalog),
                            child: const Text('Remove'),
                          ),
                        ],
                      )
                    : const Icon(Icons.chevron_right),
              ),
            if (listing.suggestions.isNotEmpty) ...[
              const _Heading('Suggested'),
              for (final suggestion in listing.suggestions)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(suggestion.name),
                  subtitle: Text(suggestion.about),
                  trailing: OutlinedButton(
                    onPressed: () => _add(suggestion),
                    child: Text(
                      'Add',
                      semanticsLabel: 'Add ${suggestion.name}',
                    ),
                  ),
                ),
            ],
          ],
        ],
      ),
    );
  }
}

class _Column extends StatelessWidget {
  const _Column({super.key, required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => SafeArea(
    child: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760),
        child: ListView.builder(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
          itemCount: children.length,
          itemBuilder: (_, index) => children[index],
        ),
      ),
    ),
  );
}

class _Heading extends StatelessWidget {
  const _Heading(this.text, {this.action});
  final String text;
  final Widget? action;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 24, bottom: 4),
    child: Row(
      children: [
        Expanded(
          child: Semantics(
            header: true,
            child: Text(text, style: Theme.of(context).textTheme.titleLarge),
          ),
        ),
        ?action,
      ],
    ),
  );
}

// ---- Signing in, for admins ---------------------------------------------------------

/// What's typed to sign in: a name and password, or a token.
class _Login {
  final user = TextEditingController();
  final password = TextEditingController();
  final token = TextEditingController();
  bool byToken = false;

  Map<String, String> get values => byToken
      ? {if (token.text.trim().isNotEmpty) 'token': token.text.trim()}
      : {
          if (user.text.trim().isNotEmpty) ...{
            'user': user.text.trim(),
            'password': password.text,
          },
        };

  void dispose() {
    user.dispose();
    password.dispose();
    token.dispose();
  }
}

class _LoginFields extends StatefulWidget {
  const _LoginFields({required this.login, this.ask, this.hint = ''});
  final _Login login;
  final CatalogAsk? ask;
  final String hint;

  @override
  State<_LoginFields> createState() => _LoginFieldsState();
}

class _LoginFieldsState extends State<_LoginFields> {
  @override
  Widget build(BuildContext context) {
    final login = widget.login;
    final ask = widget.ask;
    String or(String? label, String usual) =>
        label == null || label.isEmpty ? usual : label;
    if (ask != null && ask.password != ask.token) login.byToken = ask.token;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (ask != null && ask.title.isNotEmpty) Text(ask.title),
        if (ask != null && ask.description.isNotEmpty)
          Text(ask.description, style: PaperText.meta),
        if (login.byToken)
          TextField(
            controller: login.token,
            obscureText: true,
            autocorrect: false,
            enableSuggestions: false,
            decoration: const InputDecoration(labelText: 'Token'),
          )
        else ...[
          TextField(
            controller: login.user,
            autocorrect: false,
            enableSuggestions: false,
            decoration: InputDecoration(
              labelText: or(ask?.loginLabel, 'User name'),
              hintText: widget.hint,
              helperText: ask == null ? 'If the catalog needs one' : null,
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: login.password,
            obscureText: true,
            decoration: InputDecoration(
              labelText: or(ask?.passwordLabel, 'Password'),
            ),
          ),
        ],
        if (ask == null || ask.password && ask.token)
          TextButton(
            onPressed: () => setState(() => login.byToken = !login.byToken),
            child: Text(
              login.byToken
                  ? 'Use a user name and password'
                  : 'Use a token instead',
            ),
          ),
      ],
    );
  }
}

/// A dialog with fields and one thing to do, which shows why it failed.
class _FormDialog extends StatefulWidget {
  const _FormDialog({
    required this.title,
    required this.action,
    required this.fields,
    required this.submit,
  });
  final String title;
  final String action;
  final List<Widget> Function() fields;

  /// Returns what the dialog gives back.
  final Future<Object?> Function() submit;

  @override
  State<_FormDialog> createState() => _FormDialogState();
}

class _FormDialogState extends State<_FormDialog> {
  bool _busy = false;
  String? _error;

  Future<void> _submit() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final done = await widget.submit();
      if (mounted) Navigator.pop(context, done);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = errorMessage(error, 'That didn’t work. Try again.');
      });
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ...widget.fields(),
          if (_error case final String error)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Semantics(
                liveRegion: true,
                child: Text(
                  error,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: _busy ? null : _submit,
        child: Text(_busy ? 'Checking…' : widget.action),
      ),
    ],
  );
}

class _AddCatalog extends StatefulWidget {
  const _AddCatalog({required this.session, this.suggestion});
  final Session session;
  final CatalogSuggestion? suggestion;

  @override
  State<_AddCatalog> createState() => _AddCatalogState();
}

class _AddCatalogState extends State<_AddCatalog> {
  late final _address = TextEditingController(text: widget.suggestion?.url);
  late final _name = TextEditingController(text: widget.suggestion?.name);
  final _login = _Login();
  CatalogAsk? _ask;

  @override
  void dispose() {
    _address.dispose();
    _name.dispose();
    _login.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _FormDialog(
    title: 'Add a catalog',
    action: 'Add',
    fields: () => [
      TextField(
        controller: _address,
        autofocus: widget.suggestion == null,
        keyboardType: TextInputType.url,
        autocorrect: false,
        enableSuggestions: false,
        decoration: const InputDecoration(
          labelText: 'Address',
          hintText: 'https://example.org/opds',
        ),
      ),
      const SizedBox(height: 10),
      TextField(
        controller: _name,
        decoration: const InputDecoration(labelText: 'Name (optional)'),
      ),
      const SizedBox(height: 10),
      _LoginFields(
        login: _login,
        ask: _ask,
        hint: widget.suggestion?.user ?? '',
      ),
      const SizedBox(height: 8),
      Text(
        'For Kavita, copy the OPDS URL from its user settings. Readers never '
        'see the address or the sign-in: they stay on your server.',
        style: PaperText.meta.copyWith(color: context.colors.textSecondary),
      ),
    ],
    submit: () async {
      try {
        return await (widget.session.api ?? (throw _offline)).addCatalog(
          _address.text,
          _name.text,
          _login.values,
        );
      } on CatalogSignInNeeded catch (needed) {
        if (mounted) setState(() => _ask = needed.ask);
        throw AppError(
          _login.values.isEmpty
              ? 'This catalog needs a sign-in. Enter it, then add it again.'
              : 'The catalog didn’t accept that sign-in. Check it and try '
                    'again.',
        );
      }
    },
  );
}

class _MoveCatalog extends StatefulWidget {
  const _MoveCatalog({required this.session, required this.catalog});
  final Session session;
  final Catalog catalog;

  @override
  State<_MoveCatalog> createState() => _MoveCatalogState();
}

class _MoveCatalogState extends State<_MoveCatalog> {
  final _address = TextEditingController();

  @override
  void dispose() {
    _address.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _FormDialog(
    title: 'New address for ${widget.catalog.name}',
    action: 'Save',
    fields: () => [
      TextField(
        controller: _address,
        autofocus: true,
        keyboardType: TextInputType.url,
        autocorrect: false,
        enableSuggestions: false,
        decoration: const InputDecoration(labelText: 'Address'),
      ),
    ],
    submit: () async {
      await (widget.session.api ?? (throw _offline)).moveCatalog(
        widget.catalog.id,
        _address.text,
      );
      return true;
    },
  );
}

class _SignIn extends StatefulWidget {
  const _SignIn({
    required this.session,
    required this.catalog,
    required this.ask,
    this.page,
  });
  final Session session;
  final Catalog catalog;
  final CatalogAsk ask;
  final String? page;

  @override
  State<_SignIn> createState() => _SignInState();
}

class _SignInState extends State<_SignIn> {
  final _login = _Login();

  @override
  void dispose() {
    _login.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _FormDialog(
    title: 'Sign in to ${widget.catalog.name}',
    action: 'Sign in',
    fields: () => [_LoginFields(login: _login, ask: widget.ask)],
    submit: () async {
      try {
        await (widget.session.api ?? (throw _offline)).signInCatalog(
          widget.catalog.id,
          _login.values,
          page: widget.page,
        );
        return true;
      } on CatalogSignInNeeded {
        throw const AppError(
          'The catalog didn’t accept that sign-in. Check it and try again.',
        );
      }
    },
  );
}

// ---- One page of a catalog ------------------------------------------------------------

class CatalogView extends StatefulWidget {
  const CatalogView({
    super.key,
    required this.session,
    required this.catalog,
    this.device,
    this.link,
    this.title,
    this.words,
    this.search,
  });
  final Session session;
  final DeviceLibrary? device;
  final Catalog catalog;

  /// The page, or the first one.
  final String? link;
  final String? title;

  /// What was searched for, with the search link of the page it was typed on.
  final String? words;
  final String? search;

  @override
  State<CatalogView> createState() => _CatalogViewState();
}

class _CatalogViewState extends State<CatalogView> {
  CatalogPageData? _page;
  Object? _error;
  late String? _link = widget.link;
  late final _words = TextEditingController(text: widget.words);
  final _covers = <String, Future<Uint8List?>>{};

  /// The book being fetched, and how far it is (null when that isn't known).
  CatalogEntry? _fetching;
  String _doing = '';
  double? _done;
  (CatalogEntry, String)? _problem;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    setState(() {
      _error = null;
      _page = null;
    });
    final link = _link;
    try {
      final api = widget.session.api ?? (throw _offline);
      final page = widget.words != null && link == null
          ? await api.searchCatalog(
              widget.catalog.id,
              widget.words!,
              widget.search,
            )
          : await api.catalogPage(widget.catalog.id, link);
      if (mounted && link == _link) setState(() => _page = page);
    } catch (error) {
      if (mounted && link == _link) setState(() => _error = error);
    }
  }

  Future<void> _signIn(CatalogAsk ask) async {
    final done = await showDialog<bool>(
      context: context,
      builder: (_) => _SignIn(
        session: widget.session,
        catalog: widget.catalog,
        ask: ask,
        page: _link,
      ),
    );
    if (done == true && mounted) await _load();
  }

  void _go({String? link, String? title, String? words}) => unawaited(
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => CatalogView(
          session: widget.session,
          device: widget.device,
          catalog: widget.catalog,
          link: link,
          title: title,
          words: words,
          search: words == null ? null : _page?.search,
        ),
      ),
    ),
  );

  /// Another page of the same list, or the same one filtered: Back leaves the list.
  void _turn(String link) {
    _link = link;
    unawaited(_load());
  }

  /// Fetches a book once at a time, and shows why it failed.
  Future<void> _fetch(
    CatalogEntry entry,
    String doing,
    Future<void> Function(MonterreyApi api) work,
  ) async {
    if (_fetching != null) return;
    setState(() {
      _fetching = entry;
      _doing = doing;
      _done = null;
      _problem = null;
    });
    String? problem;
    try {
      await work(widget.session.api ?? (throw _offline));
    } on DioException catch (error) {
      problem = error.response == null
          ? 'The connection was lost. Try again.'
          : '${widget.catalog.name} couldn’t send this book. Try again later.';
    } catch (error) {
      problem = errorMessage(error, 'That didn’t work. Try again.');
    }
    if (!mounted) return;
    setState(() {
      _fetching = null;
      if (problem != null) _problem = (entry, problem);
    });
  }

  Future<void> _keep(CatalogEntry entry, CatalogFormat format) =>
      _fetch(entry, 'Adding to the library…', (api) async {
        var download = await api.keepCatalogBook(
          widget.catalog.id,
          format,
          entry.title,
        );
        while (download.running) {
          await Future<void>.delayed(const Duration(seconds: 1));
          if (!mounted) return;
          download = await api.catalogDownload(download.id);
        }
        final id = download.bookId;
        if (id == null) {
          throw AppError(download.error ?? 'The download failed.');
        }
        final book = await widget.session.bookById(id);
        if (!mounted) return;
        if (book == null) {
          throw const AppError(
            'The book is in the library, but couldn’t be opened. Look for it '
            'there.',
          );
        }
        unawaited(
          Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => BookPage(session: widget.session, summary: book),
            ),
          ),
        );
      });

  /// Downloads a book to a folder of its own for [then], and clears it after.
  Future<T> _download<T>(
    MonterreyApi api,
    CatalogEntry entry,
    CatalogFormat format,
    Future<T> Function(File file, String name) then, {
    void Function(double done)? progress,
  }) async {
    final folder = await (await getTemporaryDirectory()).createTemp('catalog');
    try {
      final file = File('${folder.path}/book.${format.kind}');
      await api.saveCatalogBook(widget.catalog.id, format, entry.title, file, (
        received,
        total,
      ) {
        if (total > 0) progress?.call(received / total);
      });
      final name = entry.title.replaceAll(
        RegExp(r'[/\\:*?"<>|\x00-\x1f]'),
        ' ',
      );
      return await then(file, '$name.${format.kind}');
    } finally {
      try {
        await folder.delete(recursive: true);
      } on FileSystemException {
        // The system clears the cache in time.
      }
    }
  }

  Future<void> _here(
    CatalogEntry entry,
    CatalogFormat format,
    DeviceLibrary device,
  ) => _fetch(
    entry,
    'Downloading…',
    (api) => _download(
      api,
      entry,
      format,
      (file, name) async {
        if (!mounted) return;
        await openFilesHere(context, device, widget.session, [
          IncomingFile(file.path, name),
        ]);
      },
      progress: (done) {
        if (mounted) setState(() => _done = done);
      },
    ),
  );

  StreamedComics? _streams;

  @override
  void dispose() {
    _words.dispose();
    _streams?.dispose();
    super.dispose();
  }

  /// Opens a comic without downloading it: its pages come as they're read (B13.4).
  Future<void> _stream(CatalogEntry entry, DeviceLibrary? device) =>
      _fetch(entry, 'Opening…', (api) async {
        final streams = _streams ??= StreamedComics(widget.session);
        await streams.adoptLook(widget.session);
        if (!mounted) return;
        final pages = entry.pages!;
        final format = entry.formats
            .where((format) => format.kind != 'epub')
            .firstOrNull;
        unawaited(
          Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => ReaderPage(
                session: streams,
                book: streamedBook(widget.catalog.id, entry),
                streamed: StreamedPages(
                  api,
                  widget.catalog.id,
                  pages.href,
                  pages.count,
                ),
                keep: device == null || format == null
                    ? null
                    : () => _download(api, entry, format, (file, name) async {
                        await device.adoptLook(widget.session);
                        return (device, await device.add(file.path, name));
                      }),
              ),
            ),
          ),
        );
      });

  @override
  Widget build(BuildContext context) {
    final page = _page;
    final error = _error;
    final title = widget.words != null
        ? 'Search: ${widget.words}'
        : widget.title ??
              (widget.link == null ? widget.catalog.name : page?.title ?? '');
    final search = page?.search ?? widget.search;
    final empty =
        page != null &&
        page.groups.isEmpty &&
        page.main.places.isEmpty &&
        page.main.entries.isEmpty;
    return Scaffold(
      appBar: AppBar(title: Text(title)),
      body: _Column(
        // A new page starts at its top.
        key: ValueKey(_link),
        children: [
          if (search != null)
            TextField(
              controller: _words,
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                hintText: 'Search ${widget.catalog.name}',
                prefixIcon: const Icon(Icons.search),
              ),
              onSubmitted: (value) {
                if (value.trim().isNotEmpty) _go(words: value.trim());
              },
            ),
          if (error is CatalogSignInNeeded)
            InlineError(message: error.message, onRetry: _load),
          if (error is CatalogSignInNeeded)
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: FilledButton(
                onPressed: () => _signIn(error.ask),
                child: const Text('Sign in'),
              ),
            )
          else if (error != null)
            InlineError(
              message: errorMessage(error, 'Could not open the catalog.'),
              onRetry: _load,
            )
          else if (page == null)
            const Padding(
              padding: EdgeInsets.all(24),
              child: Center(child: CircularProgressIndicator()),
            ),
          if (page != null) ...[
            for (final filter in page.filters)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(filter.title, style: PaperText.meta),
                    for (final link in filter.links)
                      ChoiceChip(
                        label: Text(
                          link.count == null
                              ? link.title
                              : '${link.title} (${link.count})',
                        ),
                        selected: link.active,
                        onSelected: (_) => _turn(link.href),
                      ),
                  ],
                ),
              ),
            ..._shelf(page, page.main),
            for (final shelf in page.groups) ...[
              _Heading(
                shelf.title.isEmpty ? 'More books' : shelf.title,
                action: switch (shelf.href) {
                  final String href => TextButton(
                    onPressed: () => _go(link: href, title: shelf.title),
                    child: Text(
                      'More',
                      semanticsLabel: 'More of ${shelf.title}',
                    ),
                  ),
                  null => null,
                },
              ),
              ..._shelf(page, shelf),
            ],
            if (empty)
              Padding(
                padding: const EdgeInsets.only(top: 24),
                child: Text(
                  widget.words == null
                      ? 'This page is empty.'
                      : 'Nothing matches your search.',
                ),
              ),
            if (page.previous != null || page.next != null)
              Padding(
                padding: const EdgeInsets.only(top: 16),
                child: Wrap(
                  spacing: 8,
                  children: [
                    if (page.previous case final String link)
                      OutlinedButton(
                        onPressed: () => _turn(link),
                        child: const Text('Previous page'),
                      ),
                    if (page.next case final String link)
                      OutlinedButton(
                        onPressed: () => _turn(link),
                        child: const Text('Next page'),
                      ),
                  ],
                ),
              ),
          ],
        ],
      ),
    );
  }

  Iterable<Widget> _shelf(CatalogPageData page, CatalogShelf shelf) sync* {
    for (final place in shelf.places) {
      yield ListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(place.title),
        subtitle: place.about.isEmpty && place.count == null
            ? null
            : Text(
                [
                  if (place.about.isNotEmpty) place.about,
                  if (place.count case final int count)
                    count == 1 ? '1 title' : '$count titles',
                ].join('\n'),
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
              ),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => _go(link: place.href, title: place.title),
      );
    }
    for (final entry in shelf.entries) {
      yield _entry(page, entry);
    }
  }

  Widget _entry(CatalogPageData page, CatalogEntry entry) {
    final c = context.colors;
    final meta = PaperText.meta.copyWith(color: c.textSecondary);
    final device = page.canDownload ? widget.device : null;
    final busy = _fetching != null;
    final cover = entry.cover;
    void Function()? unlessBusy(void Function() act) => busy ? null : act;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ExcludeSemantics(
            child: SizedBox(
              width: 88,
              child: FutureBuilder(
                future: cover == null ? null : _covers[cover] ??= _cover(cover),
                builder: (context, found) => BookCover(
                  title: entry.title,
                  author: entry.authors.firstOrNull,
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
                if (entry.resume) Text('Continue', style: meta),
                Text(
                  entry.title,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                if (entry.authors.isNotEmpty)
                  Text(entry.authors.join(', '), style: meta),
                if (entry.progress case final int percent when percent > 0)
                  Text(
                    percent == 100 ? 'Finished' : '$percent% read',
                    style: meta,
                  ),
                if (entry.summary.isNotEmpty)
                  Text(
                    entry.summary,
                    style: meta,
                    maxLines: page.main.entries.length == 1 ? null : 3,
                    overflow: page.main.entries.length == 1
                        ? null
                        : TextOverflow.ellipsis,
                  ),
                if (entry.formats.isEmpty &&
                    entry.pages == null &&
                    entry.otherFormats.isNotEmpty)
                  Text(
                    'Not in a format Cafe reads '
                    '(${entry.otherFormats.join(', ')}).',
                    style: meta,
                  ),
                const SizedBox(height: 6),
                if (_fetching == entry) ...[
                  Semantics(liveRegion: true, child: Text(_doing)),
                  const SizedBox(height: 6),
                  if (_done case final double done)
                    PaperProgressBar(value: done)
                  else
                    const LinearProgressIndicator(),
                ] else
                  Wrap(
                    spacing: 8,
                    children: [
                      if (entry.pages != null)
                        OutlinedButton(
                          onPressed: unlessBusy(() => _stream(entry, device)),
                          child: Text(
                            'Read',
                            semanticsLabel: 'Read ${entry.title}',
                          ),
                        ),
                      if (entry.formats.firstOrNull
                          case final CatalogFormat best) ...[
                        if (page.canKeep)
                          OutlinedButton(
                            onPressed: unlessBusy(() => _keep(entry, best)),
                            child: Text(
                              'Add to library',
                              semanticsLabel:
                                  'Add ${entry.title} to the library',
                            ),
                          ),
                        if (device != null)
                          OutlinedButton(
                            onPressed: unlessBusy(
                              () => _here(entry, best, device),
                            ),
                            child: Text(
                              entry.pages != null
                                  ? 'Download'
                                  : 'Read on this device',
                              semanticsLabel: entry.pages != null
                                  ? 'Download ${entry.title} to this device'
                                  : 'Read ${entry.title} on this device',
                            ),
                          ),
                      ],
                      if (entry.open case final String link)
                        TextButton(
                          onPressed: () => _go(link: link, title: entry.title),
                          child: Text(
                            entry.formats.isEmpty ? 'Open' : 'Details',
                            semanticsLabel: 'Open ${entry.title}',
                          ),
                        ),
                      if (entry.formats.length > 1)
                        PopupMenuButton<CatalogFormat>(
                          tooltip: 'Other formats of ${entry.title}',
                          enabled: !busy,
                          onSelected: (format) => unawaited(
                            device != null
                                ? _here(entry, format, device)
                                : _keep(entry, format),
                          ),
                          itemBuilder: (_) => [
                            for (final format in entry.formats.skip(1))
                              if (device != null || page.canKeep)
                                PopupMenuItem(
                                  value: format,
                                  child: Text(format.label),
                                ),
                          ],
                        ),
                    ],
                  ),
                if (_problem case (final of, final why) when of == entry)
                  Semantics(
                    liveRegion: true,
                    child: Text(
                      why,
                      style: PaperText.meta.copyWith(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<Uint8List?> _cover(String link) async {
    final api = widget.session.api;
    if (api == null) return null;
    try {
      return await api.bytes(api.catalogCover(widget.catalog.id, link));
    } catch (_) {
      return null; // the title's own cover shows
    }
  }
}
