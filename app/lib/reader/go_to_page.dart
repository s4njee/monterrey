import 'package:material_ui/material_ui.dart';

import '../theme/paper_theme.dart';

/// Page numbers as the book prints them (PR-5): a PDF's page labels (i, ii,
/// 1, 2…) or an EPUB's print-edition page list. [labels] has one entry per
/// place you can go to; [pages] is the number of pages in the file.
class PrintedPages {
  const PrintedPages({required this.labels, required this.pages});

  /// No printed numbers: pages are counted 1 to [pages].
  const PrintedPages.plain(this.pages) : labels = const [];

  final List<String> labels;
  final int pages;

  bool get printed => labels.isNotEmpty;

  /// Where [input] goes: the index in [labels] of the first page printed
  /// that way (ignoring case), or else, for a number, that page of the file
  /// (1-based). Null when there's no such page.
  GoToPage? find(String input) {
    final wanted = input.trim().toLowerCase();
    if (wanted.isEmpty) return null;
    for (var i = 0; i < labels.length; i++) {
      if (labels[i].trim().toLowerCase() == wanted) {
        return GoToPage.printed(i, labels[i]);
      }
    }
    final number = int.tryParse(wanted);
    if (number != null && number >= 1 && number <= pages && labels.isEmpty) {
      return GoToPage.file(number);
    }
    return null;
  }

  /// The printed number of the file's page [page] (1-based), for PDFs whose
  /// labels go one per page; null when it would just repeat [page].
  String? labelOf(int page) {
    if (labels.length != pages || page < 1 || page > pages) return null;
    final label = labels[page - 1];
    return label == '$page' ? null : label;
  }

  String get hint {
    if (!printed) return '1 to $pages';
    final first = labels.first;
    final last = labels.last;
    return first == last ? first : '$first to $last, as printed';
  }
}

/// A place found by [PrintedPages.find].
class GoToPage {
  const GoToPage.printed(int this.index, String this.label) : page = null;
  const GoToPage.file(int this.page) : index = null, label = null;

  /// The index into [PrintedPages.labels], for a printed number.
  final int? index;
  final String? label;

  /// The file's page, for a plain number.
  final int? page;
}

/// Asks which page to go to. Pops the place, or null.
Future<GoToPage?> showGoToPage(BuildContext context, PrintedPages pages) =>
    showDialog<GoToPage>(
      context: context,
      builder: (context) => _GoToPageDialog(pages: pages),
    );

class _GoToPageDialog extends StatefulWidget {
  const _GoToPageDialog({required this.pages});
  final PrintedPages pages;

  @override
  State<_GoToPageDialog> createState() => _GoToPageDialogState();
}

class _GoToPageDialogState extends State<_GoToPageDialog> {
  final _field = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _field.dispose();
    super.dispose();
  }

  void _go() {
    final found = widget.pages.find(_field.text);
    if (found == null) {
      setState(
        () => _error = _field.text.trim().isEmpty
            ? 'Enter a page number.'
            : 'There is no page ${_field.text.trim()}.',
      );
      return;
    }
    Navigator.pop(context, found);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final printed = widget.pages.printed;
    return AlertDialog(
      scrollable: true,
      title: const Text('Go to page'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            controller: _field,
            autofocus: true,
            // Printed numbers can be roman (iv) or lettered (A-1).
            keyboardType: printed ? TextInputType.text : TextInputType.number,
            textInputAction: TextInputAction.go,
            autocorrect: false,
            enableSuggestions: false,
            decoration: InputDecoration(
              labelText: 'Page',
              helperText: widget.pages.hint,
              errorText: _error,
            ),
            onChanged: (_) {
              if (_error != null) setState(() => _error = null);
            },
            onSubmitted: (_) => _go(),
          ),
          if (printed) ...[
            const SizedBox(height: 8),
            Text(
              'Numbers as the book prints them.',
              style: PaperText.status.copyWith(color: c.textTertiary),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(onPressed: _go, child: const Text('Go')),
      ],
    );
  }
}
