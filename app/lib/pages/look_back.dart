// Today's handful of past highlights, on the library's home page once the
// reader asks for them (B7.7).
import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../data/look_back.dart';
import '../data/models.dart';
import '../data/notes_export.dart';
import '../data/session.dart';
import '../theme/paper_theme.dart';
import '../ui/highlight_style.dart';
import 'common.dart';
import 'reader_page.dart';

class LookBack extends StatefulWidget {
  const LookBack({super.key, required this.session});
  final Session session;

  @override
  State<LookBack> createState() => _LookBackState();
}

class _LookBackState extends State<LookBack> {
  Session get session => widget.session;
  List<(Book, NoteEntry)> _notes = const [];

  @override
  void initState() {
    super.initState();
    session.syncUpdates.addListener(_load);
    session.addListener(_load);
    unawaited(_load());
  }

  @override
  void dispose() {
    session.syncUpdates.removeListener(_load);
    session.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    if (!session.looksBack) {
      if (_notes.isNotEmpty) setState(() => _notes = const []);
      return;
    }
    final all = {
      for (final MapEntry(key: id, value: (highlights, _))
          in (await session.allNotes()).entries)
        if (highlights.isNotEmpty) id: highlights,
    };
    final books = await session.keptBooks(all.keys);
    final missing = [
      for (final id in all.keys)
        if (!books.containsKey(id)) id,
    ];
    if (missing.isNotEmpty) books.addAll(await session.askBooks(missing));
    if (!mounted) return;
    setState(
      () => _notes = lookBack([
        for (final MapEntry(key: id, value: highlights) in all.entries)
          if (books[id] case final book? when !session.private.hides(book))
            (book, highlights),
      ], DateTime.now()),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_notes.isEmpty) return const SizedBox.shrink();
    final c = context.colors;
    final gutter = pageGutter(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(gutter, 24, gutter, 10),
          child: Semantics(
            header: true,
            child: Text(
              'From your highlights',
              style: Theme.of(context).textTheme.titleLarge,
            ),
          ),
        ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: EdgeInsets.symmetric(horizontal: gutter),
          child: IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final (book, note) in _notes)
                  Container(
                    width: 280,
                    margin: const EdgeInsetsDirectional.only(end: 14),
                    child: OutlinedButton(
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.all(16),
                        side: BorderSide(color: c.line),
                        alignment: AlignmentDirectional.topStart,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(
                            PaperRadius.control,
                          ),
                        ),
                      ),
                      onPressed: () => unawaited(
                        Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => ReaderPage(
                              session: session,
                              book: book,
                              startAt: note.locator,
                            ),
                          ),
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            '“${note.quote}”',
                            maxLines: 5,
                            overflow: TextOverflow.ellipsis,
                            style: PaperText.listItem
                                .copyWith(color: c.ink)
                                .merge(
                                  quoteStyle(c, note.color, note.underlined),
                                ),
                          ),
                          const SizedBox(height: 10),
                          Text(
                            [
                              book.title,
                              if (book.author.isNotEmpty) book.author,
                            ].join(' · '),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: PaperText.caption.copyWith(
                              color: c.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
