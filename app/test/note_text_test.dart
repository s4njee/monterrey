import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:monterrey/data/models.dart';
import 'package:monterrey/data/note_text.dart';
import 'package:monterrey/ui/note_text.dart';

void main() {
  final cases =
      jsonDecode(File('../design/note-text.json').readAsStringSync()) as Json;

  for (final one in (cases['shown'] as List).cast<Json>()) {
    test('shows ${one['name']}', () {
      expect([
        for (final block in noteBlocks(one['note'] as String))
          {
            'kind': block.kind.name,
            'start': ?block.start,
            'lines': [
              for (final line in block.lines)
                [
                  for (final run in line)
                    {
                      'text': run.text,
                      if (run.bold) 'bold': true,
                      if (run.italic) 'italic': true,
                      'link': ?run.link,
                    },
                ],
            ],
          },
      ], one['blocks']);
    });
  }
  for (final one in (cases['edits'] as List).cast<Json>()) {
    test('edits: ${one['name']}', () {
      final to = markNote(
        one['text'] as String,
        one['start'] as int,
        one['end'] as int,
        NoteMark.values.byName(one['mark'] as String),
      );
      expect({
        'text': to.text,
        'start': to.start,
        'end': to.end,
      }, one['result']);
    });
  }

  testWidgets('a note’s link opens, and the buttons mark what is chosen', (
    tester,
  ) async {
    final opened = <String>[];
    final field = TextEditingController(text: 'one two')
      ..selection = const TextSelection(baseOffset: 0, extentOffset: 3);
    await tester.pumpWidget(
      MaterialApp(
        home: Material(
          child: Column(
            children: [
              NoteText(
                'Look:\n- [here](https://example.org/)',
                open: (url) async => opened.add(url),
              ),
              TextField(controller: field),
              NoteButtons(controller: field, maxLength: 100),
            ],
          ),
        ),
      ),
    );
    await tester.tapOnText(find.textRange.ofSubstring('here'));
    expect(opened, ['https://example.org/']);
    await tester.tap(find.byTooltip('Bold'));
    expect(field.text, '**one** two');
    await tester.tap(find.byTooltip('Bold'));
    expect(field.text, 'one two');
  });
}
