// Shares a quote with its title and author, as text or as a picture (B7.7).
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../data/models.dart';
import '../theme/paper_theme.dart';
import 'quote_drag.dart';

/// The quote as a PNG in the reader's own colours, 1080 pixels wide.
Future<Uint8List> quotePicture(String quote, Book book, PaperColors c) async {
  const width = 1080.0, edge = 96.0;
  final words = quote.replaceAll(RegExp(r'\s+'), ' ').trim();
  final size = switch (words.length) {
    < 120 => 64.0,
    < 300 => 50.0,
    < 700 => 40.0,
    _ => 32.0,
  };
  TextPainter text(String text, TextStyle style, int lines) => TextPainter(
    text: TextSpan(text: text, style: style),
    textDirection: TextDirection.ltr,
    maxLines: lines,
    ellipsis: '…',
  )..layout(maxWidth: width - 2 * edge);
  final quoted = text(
    '“$words”',
    PaperText.readingBody.copyWith(fontSize: size, height: 1.45, color: c.ink),
    26,
  );
  final titled = text(
    book.title,
    PaperText.sectionTitle.copyWith(fontSize: 34, height: 1.3, color: c.ink),
    3,
  );
  final authored = text(
    book.author,
    PaperText.body.copyWith(fontSize: 28, height: 1.4, color: c.textSecondary),
    2,
  );
  final author = book.author.isEmpty ? 0.0 : authored.height;
  final content = quoted.height + 72 + titled.height + author;
  final height = math.max(width, content + 2 * edge).ceilToDouble();
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder)
    ..drawRect(Rect.fromLTWH(0, 0, width, height), Paint()..color = c.bg);
  var y = (height - content) / 2;
  quoted.paint(canvas, Offset(edge, y));
  y += quoted.height;
  canvas.drawRect(
    Rect.fromLTWH(edge, y + 30, 72, 4),
    Paint()..color = c.accent,
  );
  y += 72;
  titled.paint(canvas, Offset(edge, y));
  if (author > 0) authored.paint(canvas, Offset(edge, y + titled.height));
  final picture = recorder.endRecording();
  final image = await picture.toImage(width.toInt(), height.toInt());
  try {
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    return png!.buffer.asUint8List();
  } finally {
    image.dispose();
    picture.dispose();
    for (final painter in [quoted, titled, authored]) {
      painter.dispose();
    }
  }
}

/// Shows the quote as a picture, to share like that or as text.
Future<void> shareQuote(BuildContext context, String quote, Book book) =>
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => ShareQuoteSheet(quote: quote, book: book),
    );

class ShareQuoteSheet extends StatefulWidget {
  const ShareQuoteSheet({super.key, required this.quote, required this.book});
  final String quote;
  final Book book;

  @override
  State<ShareQuoteSheet> createState() => _ShareQuoteSheetState();
}

class _ShareQuoteSheetState extends State<ShareQuoteSheet> {
  late final Future<Uint8List> _picture = quotePicture(
    widget.quote,
    widget.book,
    context.colors,
  );
  String? _error;

  /// Opens the device's share sheet, from [button] on a tablet.
  Future<void> _share(BuildContext button, {required bool asPicture}) async {
    final box = button.findRenderObject();
    final origin = box is RenderBox
        ? box.localToGlobal(Offset.zero) & box.size
        : null;
    setState(() => _error = null);
    try {
      File? file;
      if (asPicture) {
        final folder = await getTemporaryDirectory();
        file = File('${folder.path}/Quote.png');
        await file.writeAsBytes(await _picture, flush: true);
      }
      await SharePlus.instance.share(
        ShareParams(
          text: file == null
              ? quoteWithSource(widget.quote, widget.book)
              : null,
          files: file == null
              ? null
              : [XFile(file.path, mimeType: 'image/png')],
          sharePositionOrigin: origin,
        ),
      );
    } catch (_) {
      if (mounted) setState(() => _error = 'Could not share this quote.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Share quote',
              style: PaperText.sheetTitle.copyWith(color: c.ink),
            ),
            const SizedBox(height: 18),
            ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(context).height * 0.5,
              ),
              child: FutureBuilder(
                future: _picture,
                builder: (context, snapshot) => switch (snapshot.data) {
                  final png? => Center(
                    heightFactor: 1,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        border: Border.all(color: c.line),
                        borderRadius: BorderRadius.circular(
                          PaperRadius.control,
                        ),
                      ),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(
                          PaperRadius.control,
                        ),
                        child: Image.memory(
                          png,
                          semanticLabel: quoteWithSource(
                            widget.quote,
                            widget.book,
                          ),
                        ),
                      ),
                    ),
                  ),
                  _ => const SizedBox(height: 200),
                },
              ),
            ),
            const SizedBox(height: 20),
            Wrap(
              alignment: WrapAlignment.center,
              spacing: 10,
              runSpacing: 10,
              children: [
                Builder(
                  builder: (button) => FilledButton(
                    onPressed: () => _share(button, asPicture: true),
                    child: const Text('Share picture'),
                  ),
                ),
                Builder(
                  builder: (button) => OutlinedButton(
                    onPressed: () => _share(button, asPicture: false),
                    child: const Text('Share text'),
                  ),
                ),
              ],
            ),
            if (_error case final error?)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(
                  error,
                  textAlign: TextAlign.center,
                  style: PaperText.body.copyWith(color: c.ink),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
