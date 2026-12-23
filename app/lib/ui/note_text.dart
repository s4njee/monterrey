import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import '../data/note_text.dart';
import '../reader/lookup.dart';
import '../theme/paper_theme.dart';

/// A note as it was meant (B7.2), with its links.
class NoteText extends StatefulWidget {
  const NoteText(this.note, {super.key, this.style, this.open = openInBrowser});

  final String note;
  final TextStyle? style;
  final Future<void> Function(String url) open;

  @override
  State<NoteText> createState() => _NoteTextState();
}

class _NoteTextState extends State<NoteText> {
  final _taps = <TapGestureRecognizer>[];

  void _forget() {
    for (final tap in _taps) {
      tap.dispose();
    }
    _taps.clear();
  }

  @override
  void dispose() {
    _forget();
    super.dispose();
  }

  Widget _line(List<NoteRun> runs) => Text.rich(
    TextSpan(
      children: [
        for (final run in runs)
          TextSpan(
            text: run.text,
            style: TextStyle(
              fontWeight: run.bold ? FontWeight.w700 : null,
              fontStyle: run.italic ? FontStyle.italic : null,
              decoration: run.link == null ? null : TextDecoration.underline,
            ),
            recognizer: switch (run.link) {
              null => null,
              final link => _tap(link),
            },
          ),
      ],
    ),
    style: widget.style,
  );

  TapGestureRecognizer _tap(String link) {
    final tap = TapGestureRecognizer()
      ..onTap = () => unawaited(
        widget.open(link).catchError((Object _) {
          if (mounted) {
            ScaffoldMessenger.maybeOf(context)?.showSnackBar(
              const SnackBar(content: Text('Could not open this link.')),
            );
          }
        }),
      );
    _taps.add(tap);
    return tap;
  }

  @override
  Widget build(BuildContext context) {
    _forget();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final (at, block) in noteBlocks(widget.note).indexed) ...[
          if (at > 0) const SizedBox(height: 8),
          for (final (n, line) in block.lines.indexed)
            if (block.kind == NoteBlockKind.text)
              _line(line)
            else
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ConstrainedBox(
                    constraints: const BoxConstraints(minWidth: 20),
                    child: Text(
                      block.kind == NoteBlockKind.bullets
                          ? '•'
                          : '${(block.start ?? 1) + n}. ',
                      style: widget.style,
                    ),
                  ),
                  Expanded(child: _line(line)),
                ],
              ),
        ],
      ],
    );
  }
}

/// A note's tags (B7.3).
class NoteTags extends StatelessWidget {
  const NoteTags(this.tags, {super.key});
  final List<String> tags;

  @override
  Widget build(BuildContext context) => tags.isEmpty
      ? const SizedBox.shrink()
      : Text(
          tags.map((tag) => '#$tag').join('  '),
          style: PaperText.meta.copyWith(color: context.colors.accent),
        );
}

/// Buttons for what a note can hold, for the field [controller] edits.
class NoteButtons extends StatelessWidget {
  const NoteButtons({
    super.key,
    required this.controller,
    required this.maxLength,
    this.changed,
  });

  final TextEditingController controller;
  final int maxLength;
  final VoidCallback? changed;

  void _mark(NoteMark mark) {
    final value = controller.value;
    final chosen = value.selection.isValid
        ? value.selection
        : TextSelection.collapsed(offset: value.text.length);
    final next = markNote(value.text, chosen.start, chosen.end, mark);
    if (next.text.length > maxLength) return;
    controller.value = TextEditingValue(
      text: next.text,
      selection: TextSelection(baseOffset: next.start, extentOffset: next.end),
    );
    changed?.call();
  }

  @override
  Widget build(BuildContext context) => TextFieldTapRegion(
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final (mark, icon, name) in const [
          (NoteMark.bold, Icons.format_bold, 'Bold'),
          (NoteMark.italic, Icons.format_italic, 'Italic'),
          (NoteMark.list, Icons.format_list_bulleted, 'List'),
          (NoteMark.link, Icons.link, 'Link'),
        ])
          IconButton(
            tooltip: name,
            icon: Icon(icon, size: 20),
            onPressed: () => _mark(mark),
          ),
      ],
    ),
  );
}
