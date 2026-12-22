import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../data/models.dart';
import '../data/reading_defaults.g.dart';
import '../data/reading_settings.dart';
import '../data/server_fonts.dart';
import '../reader/pdf_flow.dart';
import '../theme/paper_theme.dart';

/// A page's text, and whether it was read from a scan (B6.8).
typedef PdfWords = ({String text, bool recognised});

/// A PDF as flowing text in the reading font, page by page (backlog B6.7).
/// Turning a page here turns the PDF too, so closing it leaves off at the same
/// place.
class PdfTextPage extends StatefulWidget {
  const PdfTextPage({
    super.key,
    required this.book,
    required this.page,
    required this.pageCount,
    required this.read,
    required this.turned,
    required this.colors,
    required this.settings,
    required this.textScale,
  });

  final Book book;
  final int page;
  final int pageCount;

  /// A page's text, empty when it has none, or null when it can't be read
  /// without the server.
  final Future<PdfWords?> Function(int page) read;
  final ValueChanged<int> turned;
  final PaperColors colors;
  final ReadingSettings settings;
  final double textScale;

  @override
  State<PdfTextPage> createState() => _PdfTextPageState();
}

class _PdfTextPageState extends State<PdfTextPage> {
  late final _pages = PageController(initialPage: widget.page - 1);
  late int _page = widget.page;
  final _read = <int, Future<PdfWords?>>{};

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  void _turn(int by) {
    final to = (_page + by).clamp(1, widget.pageCount);
    if (to == _page) return;
    if (MediaQuery.disableAnimationsOf(context)) {
      _pages.jumpToPage(to - 1);
    } else {
      unawaited(
        _pages.animateToPage(
          to - 1,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOut,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.colors;
    final forward = widget.book.rtl ? -1 : 1;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
            _turn(forward),
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
            _turn(-forward),
        const SingleActivator(LogicalKeyboardKey.escape): () =>
            Navigator.of(context).maybePop(),
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          backgroundColor: c.bg,
          appBar: AppBar(
            backgroundColor: c.bg,
            foregroundColor: c.ink,
            surfaceTintColor: Colors.transparent,
            title: Text(
              'Page $_page of ${widget.pageCount}',
              style: PaperText.readerTitle.copyWith(color: c.textSecondary),
            ),
            centerTitle: true,
            actions: [
              IconButton(
                icon: const Icon(Icons.chevron_left),
                tooltip: 'Previous page',
                onPressed: _page > 1 ? () => _turn(-1) : null,
              ),
              IconButton(
                icon: const Icon(Icons.chevron_right),
                tooltip: 'Next page',
                onPressed: _page < widget.pageCount ? () => _turn(1) : null,
              ),
            ],
          ),
          body: PageView.builder(
            controller: _pages,
            reverse: widget.book.rtl,
            itemCount: widget.pageCount,
            onPageChanged: (index) {
              setState(() => _page = index + 1);
              widget.turned(index + 1);
            },
            itemBuilder: (context, index) => FutureBuilder(
              future: _read[index + 1] ??= widget.read(index + 1),
              builder: (context, words) => _text(words),
            ),
          ),
        ),
      ),
    );
  }

  Widget _text(AsyncSnapshot<PdfWords?> words) {
    final c = widget.colors;
    final s = widget.settings;
    if (words.connectionState != ConnectionState.done) {
      return const Center(child: CircularProgressIndicator());
    }
    final paragraphs = flowText(words.data?.text ?? '');
    final kept = ServerFonts.instance.byId(s.serverFont);
    final px = ReadingDefaults.basePx * s.fontScale(widget.textScale);
    // Flutter can't draw a WOFF2 upload, and a PDF has no font of its own here.
    final family = kept != null && kept.format != 'woff2'
        ? kept.cssFamily
        : s.font == ReadingFont.system
        ? null
        : s.font.family ?? ReadingFont.literata.family;
    final style = TextStyle(
      fontFamily: family,
      fontSize: px,
      height: s.lineHeight,
      letterSpacing: s.letterSpacing * px,
      wordSpacing: s.wordSpacing * px,
      color: c.ink,
    );
    final note = PaperText.caption.copyWith(color: c.textSecondary);
    return SelectionArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(24, 16, 24, 48),
        child: Center(
          child: ConstrainedBox(
            // A character is about half as wide as the type is tall.
            constraints: BoxConstraints(maxWidth: s.margins.chars * px * 0.48),
            // The reading size has the system's text size in it already.
            child: MediaQuery.withNoTextScaling(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (words.data == null)
                    Text(
                      'This page’s text needs the server. Connect, then try '
                      'again.',
                      style: style,
                    )
                  else if (paragraphs.isEmpty)
                    Text(
                      'This page has no text: it’s a picture, as in a scan. '
                      'You can still read it as a page.',
                      style: style,
                    ),
                  for (final paragraph in paragraphs)
                    Padding(
                      padding: EdgeInsets.only(
                        bottom:
                            px *
                            (s.paragraphSpacing > 0 ? s.paragraphSpacing : 0.8),
                      ),
                      child: Text(
                        paragraph,
                        style: style,
                        textAlign: s.justify
                            ? TextAlign.justify
                            : TextAlign.start,
                      ),
                    ),
                  if (words.data?.recognised ?? false)
                    Text(
                      'Read from a scan, so some words may be wrong.',
                      style: note,
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
