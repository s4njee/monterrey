import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../data/dictionaries.dart';
import '../data/session.dart';
import '../reader/lookup.dart';
import '../theme/paper_theme.dart';

/// What the reader chose to do next.
enum WordPanelAction { elsewhere, translate }

/// What the kept dictionaries say about [term], in a small panel over the page
/// (backlog B4.6), and whether looked-up words are kept (B4.7).
Future<WordPanelAction?> showWordPanel(
  BuildContext context, {
  required Session session,
  required String bookId,
  required String term,
  required String elsewhere,
  required bool translate,
  String sentence = '',
  String language = '',
}) => showModalBottomSheet<WordPanelAction>(
  context: context,
  isScrollControlled: true,
  showDragHandle: true,
  constraints: BoxConstraints(
    maxWidth: 560,
    maxHeight: MediaQuery.sizeOf(context).height * 0.6,
  ),
  builder: (context) => WordPanel(
    session: session,
    bookId: bookId,
    term: term,
    elsewhere: elsewhere,
    translate: translate,
    sentence: sentence,
    language: language,
  ),
);

/// A result's text, to keep with a word.
String meaningOf(List<DictionaryResult> results) =>
    results.firstOrNull?.entries.map((e) => e.text).join('\n\n') ?? '';

class WordPanel extends StatefulWidget {
  const WordPanel({
    super.key,
    required this.session,
    required this.bookId,
    required this.term,
    required this.elsewhere,
    required this.translate,
    this.sentence = '',
    this.language = '',
  });

  final Session session;
  final String bookId;
  final String term;

  /// Names the button that looks the word up outside the app.
  final String elsewhere;

  /// Whether to offer Translate: iOS has it in the selection menu.
  final bool translate;
  final String sentence;
  final String language;

  @override
  State<WordPanel> createState() => _WordPanelState();
}

class _WordPanelState extends State<WordPanel> {
  late final _results = Dictionaries.instance.lookUp(widget.term);

  @override
  void initState() {
    super.initState();
    if (widget.session.keepWords) unawaited(_keep());
  }

  Future<void> _keep() async {
    try {
      await widget.session.keepWord(
        widget.bookId,
        widget.term,
        meaning: meaningOf(_results),
        sentence: widget.sentence,
        language: widget.language,
      );
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  bool _failed = false;

  Future<void> _setKeep(bool on) async {
    await widget.session.setKeepWords(on);
    if (mounted) setState(() {});
    if (on) await _keep();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final text = Theme.of(context).textTheme;
    return SafeArea(
      top: false,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Flexible(
            child: SelectionArea(
              child: ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
                children: [
                  Semantics(
                    header: true,
                    child: Text(widget.term, style: text.headlineSmall),
                  ),
                  if (_results.isEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: Text(
                        'No dictionary on this device has “${widget.term}”.',
                      ),
                    ),
                  for (final result in _results) ...[
                    const SizedBox(height: 14),
                    Text(
                      result.dictionary,
                      style: PaperText.status.copyWith(color: c.textTertiary),
                    ),
                    for (final entry in result.entries) ...[
                      const SizedBox(height: 4),
                      if (entry.word != widget.term)
                        Text(
                          entry.word,
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                      Text(entry.text, style: TextStyle(color: c.ink)),
                    ],
                  ],
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Wrap(
              children: [
                TextButton(
                  onPressed: () =>
                      Navigator.pop(context, WordPanelAction.elsewhere),
                  child: Text(widget.elsewhere),
                ),
                if (widget.translate)
                  TextButton(
                    onPressed: () =>
                        Navigator.pop(context, WordPanelAction.translate),
                    child: const Text('Translate'),
                  ),
              ],
            ),
          ),
          SwitchListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 24),
            title: const Text('Keep words I look up'),
            subtitle: Text(
              _failed
                  ? 'This word could not be kept.'
                  : 'With their sentence and book, to review later.',
            ),
            value: widget.session.keepWords,
            onChanged: (on) => unawaited(_setKeep(on)),
          ),
        ],
      ),
    );
  }
}

/// Asked once, before any text leaves the device for a translation service
/// (B4.6). Pops the service, or null.
Future<TranslateService?> askTranslateService(
  BuildContext context,
  String text,
) => showDialog<TranslateService>(
  context: context,
  builder: (context) => _TranslateDialog(text: translateText(text)),
);

class _TranslateDialog extends StatefulWidget {
  const _TranslateDialog({required this.text});
  final String text;

  @override
  State<_TranslateDialog> createState() => _TranslateDialogState();
}

class _TranslateDialogState extends State<_TranslateDialog> {
  var _service = TranslateService.google;

  @override
  Widget build(BuildContext context) => AlertDialog(
    constraints: const BoxConstraints(minWidth: 280, maxWidth: 520),
    title: const Text('Translate'),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '“${widget.text}”',
            maxLines: 4,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: context.colors.textSecondary),
          ),
          const SizedBox(height: 8),
          RadioGroup<TranslateService>(
            groupValue: _service,
            onChanged: (value) => setState(() => _service = value ?? _service),
            child: Column(
              children: [
                for (final s in TranslateService.values)
                  RadioListTile(
                    contentPadding: EdgeInsets.zero,
                    value: s,
                    title: Text(s.label),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          Text(
            'This device has no translator of its own. ${_service.label} opens '
            'in your browser, and the text you select is sent to it. You won’t '
            'be asked again. To change this later, open Words in Settings.',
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
        onPressed: () => Navigator.pop(context, _service),
        child: Text('Open ${_service.label}'),
      ),
    ],
  );
}
