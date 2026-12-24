import 'dart:async';

import 'package:flutter_readium/flutter_readium.dart'
    show Locator, TextSearchResult;
import 'package:material_ui/material_ui.dart';

import '../data/api.dart';
import '../theme/paper_theme.dart';
import 'reader_side_panel.dart';

/// Search-as-you-type in the open EPUB. [search] runs Readium's on-device
/// search; tapping a result pops the sheet with its Locator. [initial] is
/// searched straight away (Search in book from the selection menu).
class BookSearchSheet extends StatefulWidget {
  const BookSearchSheet({
    super.key,
    required this.search,
    this.pageName,
    this.initial = '',
    this.onOpen,
    this.onQuery,
    this.onClose,
  });

  final Future<List<TextSearchResult>> Function(String query) search;

  /// Names a result's page: "Page 14" by the printed number, for PDFs (PR-5).
  final String Function(int page)? pageName;
  final String initial;

  /// Shows a match. Set beside the page (TAB-9): the panel stays open, so the
  /// next match is a tap away. Without it, a match closes the sheet with it.
  final ValueChanged<Locator>? onOpen;

  /// Told what's being searched, so reopening the panel searches it again.
  final ValueChanged<String>? onQuery;

  /// Shown as a panel beside the page when set: Done calls this.
  final VoidCallback? onClose;

  @override
  State<BookSearchSheet> createState() => _BookSearchSheetState();
}

class _BookSearchSheetState extends State<BookSearchSheet> {
  Timer? _debounce;
  String _query = '';
  List<TextSearchResult>? _results;
  bool _failed = false;
  String? _failure;
  int _request = 0;

  /// The match last shown, marked in the list while stepping through them.
  int? _shown;
  late final _field = TextEditingController(text: widget.initial);

  @override
  void initState() {
    super.initState();
    final query = widget.initial.trim();
    if (query.length >= 2) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _run(query));
    }
  }

  void _changed(String value) {
    _debounce?.cancel();
    final query = value.trim();
    if (query.length < 2) {
      setState(() {
        _query = query;
        _results = null;
      });
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 350), () => _run(query));
  }

  Future<void> _run(String query) async {
    final request = ++_request;
    widget.onQuery?.call(query);
    setState(() {
      _query = query;
      _shown = null;
    });
    try {
      final results = await widget.search(query);
      if (!mounted || request != _request) return;
      setState(() {
        _results = results;
        _failed = false;
      });
    } catch (error) {
      if (mounted && request == _request) {
        setState(() {
          _failed = true;
          _failure = error is AppError ? error.message : null;
        });
      }
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _field.dispose();
    super.dispose();
  }

  bool get _panel => widget.onClose != null;

  void _open(int index, Locator locator) {
    if (widget.onOpen case final open?) {
      // Beside the page: put the keyboard away so the match can be seen.
      FocusManager.instance.primaryFocus?.unfocus();
      setState(() => _shown = index);
      open(locator);
    } else {
      Navigator.pop<Locator>(context, locator);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final results = _results;
    final body = PaperText.description.copyWith(color: c.ink, height: 1.5);
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Semantics(
                header: true,
                child: Text(
                  'Search in book',
                  style: PaperText.sheetTitle.copyWith(color: c.ink),
                ),
              ),
            ),
            if (_panel) PanelDone(onClose: widget.onClose),
          ],
        ),
        const SizedBox(height: PaperSpace.s12),
        TextField(
          controller: _field,
          autofocus: widget.initial.isEmpty,
          textInputAction: TextInputAction.search,
          decoration: const InputDecoration(
            hintText: 'Words or a phrase',
            hintMaxLines: 2,
            prefixIcon: Icon(Icons.search),
          ),
          onChanged: _changed,
          onSubmitted: (v) => _run(v.trim()),
        ),
        const SizedBox(height: PaperSpace.s12),
        if (_failed)
          Text(
            _failure ?? 'Search failed. Try again.',
            style: PaperText.body.copyWith(color: c.accent),
          )
        else if (results != null)
          Semantics(
            liveRegion: true,
            child: Text(
              results.isEmpty
                  ? 'No matches for “$_query”.'
                  : '${results.length} ${results.length == 1 ? 'match' : 'matches'}',
              style: PaperText.caption.copyWith(color: c.textSecondary),
            ),
          ),
        Expanded(
          child: ListView.separated(
            itemCount: results?.length ?? 0,
            separatorBuilder: (_, _) => Divider(height: 1, color: c.line),
            itemBuilder: (context, i) {
              final r = results![i];
              final text = r.locator.text;
              final page = r.locator.locations?.position;
              final meta = [
                r.chapterTitle,
                if (page != null) widget.pageName?.call(page) ?? 'Page $page',
              ].whereType<String>().join(' · ');
              final shown = _shown == i;
              return Semantics(
                selected: shown,
                child: InkWell(
                  onTap: () => _open(i, r.locator),
                  child: Ink(
                    color: shown ? c.highlight.withValues(alpha: 0.35) : null,
                    padding: const EdgeInsets.symmetric(
                      vertical: 12,
                      horizontal: 4,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (meta.isNotEmpty)
                          Text(
                            meta,
                            style: PaperText.status.copyWith(
                              color: c.textTertiary,
                            ),
                          ),
                        Text.rich(
                          TextSpan(
                            style: body,
                            children: [
                              TextSpan(
                                text: '…${_tail(text?.before ?? '', 70)}',
                              ),
                              TextSpan(
                                text: text?.highlight ?? '',
                                style: TextStyle(backgroundColor: c.highlight),
                              ),
                              TextSpan(
                                text: '${(text?.after ?? '').trimRight()}…',
                              ),
                            ],
                          ),
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
    if (_panel) {
      return ReaderSidePanel(
        label: 'Search in book',
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            22,
            14,
            22,
            MediaQuery.viewInsetsOf(context).bottom + 16,
          ),
          child: content,
        ),
      );
    }
    return SafeArea(
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * 0.7,
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            24,
            0,
            24,
            MediaQuery.viewInsetsOf(context).bottom + 16,
          ),
          child: content,
        ),
      ),
    );
  }
}

/// The last [n] characters, so the match stays visible in a short snippet.
String _tail(String s, int n) =>
    (s.length <= n ? s : s.substring(s.length - n)).trimLeft();
