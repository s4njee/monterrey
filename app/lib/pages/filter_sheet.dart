// Filters that combine, and saving them under a name (backlog B10.5).
import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../data/api.dart';
import '../data/filters.dart';
import '../data/reading_marks.dart';
import '../data/session.dart';
import '../theme/paper_theme.dart';
import 'choose_books.dart';
import 'common.dart';

/// Chooses filters for a shelf. [onChange] applies each change at once;
/// [onOpen] shows a saved filter instead.
class FilterSheet extends StatefulWidget {
  const FilterSheet({
    super.key,
    required this.session,
    required this.filters,
    required this.status,
    required this.query,
    required this.series,
    required this.onChange,
    required this.onOpen,
    this.chooseStatus = true,
  });

  final Session session;
  final BookFilters filters;
  final String status;

  /// Off in a collection, whose books are listed whatever their status.
  final bool chooseStatus;

  /// The listing as a saved filter keeps it, for these filters and status.
  final String Function(BookFilters, String) query;

  /// Whether the shelf shows series, as a saved filter remembers.
  final bool series;
  final void Function(BookFilters, String) onChange;
  final ValueChanged<SavedFilter> onOpen;

  @override
  State<FilterSheet> createState() => _FilterSheetState();
}

class _FilterSheetState extends State<FilterSheet> {
  late BookFilters _filters = widget.filters;
  late String _status = widget.status;
  final _name = TextEditingController();
  bool _pin = false;
  List<SavedFilter> _saved = const [];
  List<String> _languages = const [];
  String _role = 'person';
  Timer? _typed;

  MonterreyApi? get _api => widget.session.api;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
    unawaited(_loadLanguages());
  }

  @override
  void dispose() {
    _typed?.cancel();
    _name.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final items = await _api!.items('filter');
      if (!mounted) return;
      setState(
        () => _saved = [
          for (final item in items) SavedFilter.fromJson(item),
        ]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase())),
      );
    } catch (_) {
      // Offline: only what's saved is missing.
    }
  }

  Future<void> _loadLanguages() async {
    try {
      final found = await _api!.browse('language');
      if (mounted) {
        setState(
          () => _languages = [for (final (name, _) in found.names) name],
        );
      }
    } catch (_) {}
  }

  void _change(BookFilters filters, [String? status]) {
    setState(() {
      _filters = filters;
      _status = status ?? _status;
    });
    widget.onChange(_filters, _status);
  }

  Future<void> _keep(SavedFilter filter, {bool delete = false}) async {
    try {
      await _api!.putItem('filter', filter.id, delete ? null : filter.value);
      await _load();
    } catch (error) {
      if (mounted) {
        say(context, errorMessage(error, 'Could not save this filter.'));
      }
    }
  }

  Future<void> _save() async {
    final name = _name.text.trim();
    if (name.isEmpty) return;
    final same = _saved
        .where((f) => f.name.toLowerCase() == name.toLowerCase())
        .firstOrNull;
    await _keep(
      SavedFilter(
        id: same?.id ?? newReadingMarkId(),
        name: name,
        query: widget.query(_filters, _status),
        series: widget.series,
        pinned: _pin,
      ),
    );
    if (!mounted) return;
    setState(() {
      _name.clear();
      _pin = false;
    });
  }

  Widget _choice(
    String label,
    Map<String, String> options,
    String value,
    ValueChanged<String> choose,
  ) => MergeSemantics(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: PaperText.caption.copyWith(
            color: context.colors.textSecondary,
          ),
        ),
        const SizedBox(height: 4),
        InputDecorator(
          decoration: const InputDecoration(
            contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          ),
          child: DropdownButtonHideUnderline(
            child: DropdownButton<String>(
              isExpanded: true,
              value: value,
              onChanged: (chosen) => choose(chosen ?? ''),
              items: [
                for (final entry in options.entries)
                  DropdownMenuItem(
                    value: entry.key,
                    child: Text(entry.value, overflow: TextOverflow.ellipsis),
                  ),
              ],
            ),
          ),
        ),
      ],
    ),
  );

  Widget _number(String label, String name) => TextFormField(
    key: ValueKey(name),
    initialValue: _filters[name],
    keyboardType: TextInputType.number,
    decoration: InputDecoration(labelText: label),
    onChanged: (value) {
      _typed?.cancel();
      _typed = Timer(
        const Duration(milliseconds: 500),
        () => _change(_filters.withValue(name, value.trim())),
      );
    },
  );

  @override
  Widget build(BuildContext context) {
    final language = _filters['language'];
    final chips = _filters.chips;
    final gap = const SizedBox(height: 12);
    // One under the other where half the width is too little for the words.
    final narrow =
        MediaQuery.sizeOf(context).width /
            MediaQuery.textScalerOf(context).scale(1) <
        360;
    Widget pair(Widget a, Widget b) => narrow
        ? Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [a, const SizedBox(height: 12), b],
          )
        : Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: a),
              const SizedBox(width: 12),
              Expanded(child: b),
            ],
          );
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.75,
      maxChildSize: 0.95,
      builder: (context, scroll) => ListView(
        controller: scroll,
        padding: EdgeInsets.fromLTRB(
          20,
          0,
          20,
          20 + MediaQuery.viewInsetsOf(context).bottom,
        ),
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'Filters',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
              if (chips.isNotEmpty || _status.isNotEmpty)
                TextButton(
                  onPressed: () => _change(const BookFilters(), ''),
                  child: const Text('Clear all'),
                ),
            ],
          ),
          if (chips.isNotEmpty)
            Wrap(
              spacing: 8,
              children: [
                for (final (label, without) in chips)
                  InputChip(
                    label: Text(label),
                    deleteButtonTooltipMessage: 'Remove filter: $label',
                    onDeleted: () => _change(without),
                  ),
              ],
            ),
          gap,
          _choice(
            'Made by or about',
            termRoles,
            _role,
            (role) => setState(() => _role = role),
          ),
          gap,
          Autocomplete<String>(
            key: ValueKey(_role),
            optionsBuilder: (value) async {
              final find = value.text.trim();
              if (find.isEmpty) return const [];
              try {
                final found = await _api!.browse(_role, find: find, limit: 30);
                return [for (final (name, _) in found.names) name];
              } catch (_) {
                return const [];
              }
            },
            onSelected: (name) => _change(_filters.withTerm(_role, name)),
            fieldViewBuilder: (context, text, focus, submit) => TextField(
              controller: text,
              focusNode: focus,
              decoration: const InputDecoration(
                labelText: 'Name',
                helperText: 'Type part of a name, and choose it.',
                helperMaxLines: 3,
              ),
              onSubmitted: (_) => submit(),
            ),
          ),
          gap,
          pair(
            _choice(
              'Kind',
              filterKinds,
              _filters['kind'],
              (v) => _change(_filters.withValue('kind', v)),
            ),
            _choice(
              'Format',
              filterFormats,
              _filters['format'],
              (v) => _change(_filters.withValue('format', v)),
            ),
          ),
          gap,
          pair(
            widget.chooseStatus
                ? _choice(
                    'Status',
                    filterStatuses,
                    _status,
                    (v) => _change(_filters, v),
                  )
                : const SizedBox(),
            _choice(
              'Your rating',
              filterRatings,
              _filters['rating'],
              (v) => _change(_filters.withValue('rating', v)),
            ),
          ),
          gap,
          _choice(
            'Language',
            {
              '': 'Any language',
              for (final code in {
                ..._languages,
                if (language.isNotEmpty) language,
              })
                code: languageName(code),
            },
            language,
            (v) => _change(_filters.withValue('language', v)),
          ),
          gap,
          pair(_number('From year', 'yearFrom'), _number('To year', 'yearTo')),
          gap,
          pair(
            _number('Pages, at least', 'pagesMin'),
            _number('Pages, at most', 'pagesMax'),
          ),
          const SizedBox(height: 24),
          Text('Saved filters', style: Theme.of(context).textTheme.titleMedium),
          for (final filter in _saved)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(filter.name),
              onTap: () {
                Navigator.pop(context);
                widget.onOpen(filter);
              },
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: filter.pinned
                        ? 'Take ${filter.name} off the home page'
                        : 'Pin ${filter.name} to the home page',
                    isSelected: filter.pinned,
                    icon: Icon(
                      filter.pinned ? Icons.push_pin : Icons.push_pin_outlined,
                    ),
                    onPressed: () => _keep(
                      SavedFilter(
                        id: filter.id,
                        name: filter.name,
                        query: filter.query,
                        series: filter.series,
                        pinned: !filter.pinned,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Delete ${filter.name}',
                    icon: const Icon(Icons.delete_outline),
                    onPressed: () => _keep(filter, delete: true),
                  ),
                ],
              ),
            ),
          TextField(
            controller: _name,
            maxLength: 80,
            decoration: const InputDecoration(labelText: 'Save this filter as'),
            onChanged: (_) => setState(() {}),
            onSubmitted: (_) => _save(),
          ),
          Row(
            children: [
              Expanded(
                child: CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  title: const Text('Pin to the home page'),
                  value: _pin,
                  onChanged: (value) => setState(() => _pin = value!),
                ),
              ),
              TextButton(
                onPressed: _name.text.trim().isEmpty ? null : _save,
                child: const Text('Save'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
