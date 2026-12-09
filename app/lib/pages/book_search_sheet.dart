import 'dart:async';

import 'package:flutter_readium/flutter_readium.dart'
    show Locator, TextSearchResult;
import 'package:material_ui/material_ui.dart';

import '../theme/paper_theme.dart';

/// Search-as-you-type in the open EPUB. [search] runs Readium's on-device
/// search; tapping a result pops the sheet with its Locator. [initial] is
/// searched straight away (Search in book from the selection menu).
class BookSearchSheet extends StatefulWidget {
  const BookSearchSheet({super.key, required this.search, this.initial = ''});

  final Future<List<TextSearchResult>> Function(String query) search;
  final String initial;

  @override
  State<BookSearchSheet> createState() => _BookSearchSheetState();
}

class _BookSearchSheetState extends State<BookSearchSheet> {
  Timer? _debounce;
  String _query = '';
  List<TextSearchResult>? _results;
  bool _failed = false;
  int _request = 0;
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
    setState(() => _query = query);
    try {
      final results = await widget.search(query);
      if (!mounted || request != _request) return;
      setState(() {
        _results = results;
        _failed = false;
      });
    } catch (_) {
      if (mounted && request == _request) setState(() => _failed = true);
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _field.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final results = _results;
    final body = PaperText.description.copyWith(color: c.ink, height: 1.5);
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
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Search in book',
                style: PaperText.sheetTitle.copyWith(color: c.ink),
              ),
              const SizedBox(height: PaperSpace.s12),
              TextField(
                controller: _field,
                autofocus: widget.initial.isEmpty,
                textInputAction: TextInputAction.search,
                decoration: const InputDecoration(
                  hintText: 'Words or a phrase',
                  prefixIcon: Icon(Icons.search),
                ),
                onChanged: _changed,
                onSubmitted: (v) => _run(v.trim()),
              ),
              const SizedBox(height: PaperSpace.s12),
              if (_failed)
                Text(
                  'Search failed. Try again.',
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
                      if (page != null) 'Page $page',
                    ].whereType<String>().join(' · ');
                    return InkWell(
                      onTap: () => Navigator.pop<Locator>(context, r.locator),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 12),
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
                                    style: TextStyle(
                                      backgroundColor: c.highlight,
                                    ),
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
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The last [n] characters, so the match stays visible in a short snippet.
String _tail(String s, int n) =>
    (s.length <= n ? s : s.substring(s.length - n)).trimLeft();
