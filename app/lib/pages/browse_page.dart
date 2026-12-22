// Every author, artist, genre and so on in the library, each leading to its
// books (backlog B10.5).
import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../data/filters.dart';
import '../data/session.dart';
import '../ui/paper_widgets.dart';
import 'common.dart';
import 'library_page.dart';

/// Opens everything by a person, or in a genre, tag and so on.
Future<void> openTerm(
  BuildContext context,
  Session session,
  String role,
  String name,
) => openShelf(
  context,
  session,
  ShelfChoice(filters: BookFilters.of(role, name), title: name, series: false),
);

Future<void> openShelf(
  BuildContext context,
  Session session,
  ShelfChoice choice,
) => Navigator.of(context).push(
  MaterialPageRoute<void>(
    builder: (_) => LibraryPage(session: session, choice: choice),
  ),
);

class BrowsePage extends StatefulWidget {
  const BrowsePage({super.key, required this.session});
  final Session session;

  @override
  State<BrowsePage> createState() => _BrowsePageState();
}

class _BrowsePageState extends State<BrowsePage> {
  final _find = TextEditingController();
  Timer? _wait;
  int _request = 0;
  String _role = browseRoles.keys.first;
  ({List<(String, int)> names, int total})? _names;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _wait?.cancel();
    _find.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final request = ++_request;
    try {
      final names = await widget.session.api!.browse(
        _role,
        find: _find.text.trim(),
        limit: 500,
      );
      if (!mounted || request != _request) return;
      setState(() {
        _names = names;
        _error = null;
      });
    } catch (error) {
      if (!mounted || request != _request) return;
      setState(
        () => _error = errorMessage(error, 'Could not load these names.'),
      );
    }
  }

  void _choose(String role) {
    setState(() {
      _role = role;
      _names = null;
    });
    unawaited(_load());
  }

  @override
  Widget build(BuildContext context) {
    final gutter = pageGutter(context);
    final names = _names;
    final more = names == null ? 0 : names.total - names.names.length;
    return Scaffold(
      appBar: AppBar(title: const Text('Browse')),
      body: SafeArea(
        child: CustomScrollView(
          slivers: [
            SliverToBoxAdapter(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                padding: EdgeInsets.symmetric(horizontal: gutter, vertical: 8),
                child: Row(
                  spacing: 8,
                  children: [
                    for (final entry in browseRoles.entries)
                      ChoiceChip(
                        showCheckmark: false,
                        label: Text(entry.value),
                        selected: entry.key == _role,
                        onSelected: (_) => _choose(entry.key),
                      ),
                  ],
                ),
              ),
            ),
            SliverPadding(
              padding: EdgeInsets.symmetric(horizontal: gutter),
              sliver: SliverList.list(
                children: [
                  TextField(
                    controller: _find,
                    decoration: InputDecoration(
                      labelText: 'Find in ${browseRoles[_role]!.toLowerCase()}',
                      prefixIcon: const Icon(Icons.search),
                    ),
                    onChanged: (_) {
                      _wait?.cancel();
                      _wait = Timer(const Duration(milliseconds: 250), _load);
                    },
                  ),
                  const SizedBox(height: 8),
                  if (_error != null)
                    InlineError(message: _error!, onRetry: _load)
                  else if (names == null)
                    const LinearProgressIndicator()
                  else if (names.names.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 16),
                      child: Text(
                        _find.text.trim().isEmpty
                            ? 'No book in the library says.'
                            : 'Nothing by that name.',
                      ),
                    ),
                ],
              ),
            ),
            if (names != null && _error == null)
              SliverPadding(
                padding: EdgeInsets.symmetric(horizontal: gutter),
                sliver: SliverList.builder(
                  itemCount: names.names.length,
                  itemBuilder: (context, index) {
                    final (name, books) = names.names[index];
                    return PaperListRow(
                      title: name,
                      trailing: '$books',
                      onTap: () =>
                          openTerm(context, widget.session, _role, name),
                    );
                  },
                ),
              ),
            SliverPadding(
              padding: EdgeInsets.fromLTRB(gutter, 16, gutter, 28),
              sliver: SliverToBoxAdapter(
                child: more > 0
                    ? Text('$more more. Type part of a name to find one.')
                    : null,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
