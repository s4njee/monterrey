import 'package:material_ui/material_ui.dart';

import '../data/models.dart';
import '../data/notes_export.dart';
import '../data/reading_marks.dart';
import '../data/sync_journal.dart';
import '../theme/paper_theme.dart';
import '../ui/highlight_style.dart';
import '../ui/note_text.dart';

Future<Json?> editHighlight(
  BuildContext context, {
  required Json locator,
  SyncRecord? record,
  bool noteOnly = false,
  Map<String, String> colorNames = const {},
}) async {
  final note = record?.value['note'] as String? ?? '';
  final result = await showDialog<_EditResult>(
    context: context,
    builder: (_) => _MarkEditor(
      title: noteOnly
          ? (note.trim().isEmpty ? 'Add note' : 'Edit note')
          : 'Edit quote',
      anchor: highlightQuote(locator),
      note: note,
      color: record?.value['color'] as String? ?? 'paper',
      underline: record?.value['style'] == 'underline',
      tags: noteTags(record?.value ?? const {}),
      colorNames: colorNames,
      requiresNote: noteOnly,
      deleteLabel: noteOnly
          ? (note.trim().isNotEmpty ? 'Delete note' : null)
          : (record != null ? 'Delete quote' : null),
      deleteWarning: !noteOnly && note.trim().isNotEmpty
          ? 'Deleting this quote also removes its attached note.'
          : null,
    ),
  );
  if (result == null) return null;
  if (result.deleted && !noteOnly) return {'deleted': true};
  return {
    'locator': locator,
    'color': result.color ?? 'paper',
    'style': result.underline ? 'underline' : 'highlight',
    'note': result.deleted ? '' : result.note,
    'tags': result.tags,
  };
}

/// Null is cancel. An empty result comes only from the Delete note button.
Future<({String note, List<String> tags})?> editPageNote(
  BuildContext context, {
  required String location,
  ReadingMark? record,
}) async {
  final result = await showDialog<_EditResult>(
    context: context,
    builder: (_) => _MarkEditor(
      title: record == null ? 'Add page note' : 'Edit page note',
      anchor: location,
      note: record?.note ?? '',
      tags: record?.tags ?? const [],
      requiresNote: true,
      deleteLabel: record == null ? null : 'Delete note',
    ),
  );
  return result == null
      ? null
      : (note: result.deleted ? '' : result.note, tags: result.tags);
}

/// Names a bookmark; '' takes the name away, and null is a cancel.
Future<String?> editBookmarkName(
  BuildContext context, {
  required String location,
  required String name,
}) async => (await showDialog<_EditResult>(
  context: context,
  builder: (_) => _MarkEditor(
    title: 'Name bookmark',
    anchor: location,
    note: name,
    requiresNote: false,
    name: true,
  ),
))?.note;

typedef _EditResult = ({
  String note,
  List<String> tags,
  String? color,
  bool underline,
  bool deleted,
});

class _MarkEditor extends StatefulWidget {
  const _MarkEditor({
    required this.title,
    required this.anchor,
    required this.note,
    required this.requiresNote,
    this.tags = const [],
    this.color,
    this.underline = false,
    this.colorNames = const {},
    this.deleteLabel,
    this.deleteWarning,
    this.name = false,
  });

  final String title;
  final String anchor;
  final String note;
  final bool requiresNote;

  /// A bookmark's name, on one line, rather than a note.
  final bool name;
  final List<String> tags;
  final String? color;
  final bool underline;
  final Map<String, String> colorNames;
  final String? deleteLabel;
  final String? deleteWarning;

  @override
  State<_MarkEditor> createState() => _MarkEditorState();
}

class _MarkEditorState extends State<_MarkEditor> {
  late final _note = TextEditingController(text: widget.note);
  late final _tags = TextEditingController(text: widget.tags.join(', '));
  late String? _color = widget.color;
  late bool _underline = widget.underline;

  @override
  void dispose() {
    _note.dispose();
    _tags.dispose();
    super.dispose();
  }

  Future<void> _delete() async {
    final warning = widget.deleteWarning;
    if (warning != null) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(widget.deleteLabel!),
          content: Text(warning),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Delete'),
            ),
          ],
        ),
      );
      if (!mounted || confirmed != true) return;
    }
    _done('', deleted: true);
  }

  void _done(String note, {bool deleted = false}) => Navigator.pop(context, (
    note: note,
    tags: typedTags(_tags.text),
    color: _color,
    underline: _underline,
    deleted: deleted,
  ));

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    content: SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            widget.anchor,
            maxLines: 5,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.bodyLarge,
          ),
          const SizedBox(height: 12),
          TextField(
            autofocus:
                widget.name || widget.note.isEmpty && widget.requiresNote,
            controller: _note,
            decoration: InputDecoration(
              labelText: widget.name ? 'Name' : 'Note',
            ),
            minLines: widget.name ? 1 : 2,
            maxLines: widget.name ? 1 : 5,
            maxLength: widget.name ? 200 : 4000,
            onChanged: (_) => setState(() {}),
          ),
          if (!widget.name)
            NoteButtons(
              controller: _note,
              maxLength: 4000,
              changed: () => setState(() {}),
            ),
          if (!widget.name)
            TextField(
              controller: _tags,
              autocorrect: false,
              decoration: const InputDecoration(
                labelText: 'Tags',
                hintText: 'Separated by commas',
              ),
            ),
          if (_color != null) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              children: [
                for (final entry in colorLabels(widget.colorNames).entries)
                  ChoiceChip(
                    label: Text(entry.value),
                    selected: _color == entry.key,
                    selectedColor: highlightTint(context.colors, entry.key),
                    onSelected: (_) => setState(() => _color = entry.key),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              children: [
                for (final (label, underline) in const [
                  ('Highlight', false),
                  ('Underline', true),
                ])
                  ChoiceChip(
                    label: Text(label),
                    selected: _underline == underline,
                    onSelected: (_) => setState(() => _underline = underline),
                  ),
              ],
            ),
          ],
        ],
      ),
    ),
    actions: [
      if (widget.deleteLabel case final String label)
        TextButton(onPressed: _delete, child: Text(label)),
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: widget.requiresNote && _note.text.trim().isEmpty
            ? null
            : () => _done(_note.text.trim()),
        child: const Text('Save'),
      ),
    ],
  );
}
