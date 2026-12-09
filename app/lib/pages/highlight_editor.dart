import 'package:material_ui/material_ui.dart';

import '../data/models.dart';
import '../data/reading_marks.dart';
import '../data/sync_journal.dart';
import '../theme/paper_theme.dart';
import '../ui/highlight_style.dart';

Future<Json?> editHighlight(
  BuildContext context, {
  required Json locator,
  SyncRecord? record,
  bool noteOnly = false,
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
    'note': result.deleted ? '' : result.note,
  };
}

/// Null is cancel. An empty result comes only from the Delete note button.
Future<String?> editPageNote(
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
      requiresNote: true,
      deleteLabel: record == null ? null : 'Delete note',
    ),
  );
  return result == null ? null : (result.deleted ? '' : result.note);
}

typedef _EditResult = ({String note, String? color, bool deleted});

class _MarkEditor extends StatefulWidget {
  const _MarkEditor({
    required this.title,
    required this.anchor,
    required this.note,
    required this.requiresNote,
    this.color,
    this.deleteLabel,
    this.deleteWarning,
  });

  final String title;
  final String anchor;
  final String note;
  final bool requiresNote;
  final String? color;
  final String? deleteLabel;
  final String? deleteWarning;

  @override
  State<_MarkEditor> createState() => _MarkEditorState();
}

class _MarkEditorState extends State<_MarkEditor> {
  late final _note = TextEditingController(text: widget.note);
  late String? _color = widget.color;

  @override
  void dispose() {
    _note.dispose();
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
    Navigator.pop(context, (note: '', color: _color, deleted: true));
  }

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
            autofocus: widget.note.isEmpty && widget.requiresNote,
            controller: _note,
            decoration: const InputDecoration(labelText: 'Note'),
            minLines: 2,
            maxLines: 5,
            maxLength: 3500,
            onChanged: (_) => setState(() {}),
          ),
          if (_color != null) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              children: [
                for (final entry in highlightColors.entries)
                  ChoiceChip(
                    label: Text(entry.value),
                    selected: _color == entry.key,
                    selectedColor: highlightTint(context.colors, entry.key),
                    onSelected: (_) => setState(() => _color = entry.key),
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
            : () => Navigator.pop(context, (
                note: _note.text.trim(),
                color: _color,
                deleted: false,
              )),
        child: const Text('Save'),
      ),
    ],
  );
}
