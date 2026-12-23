// Holding a quote drags it into another app, with its title and author
// (backlog B11.2).
import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../data/incoming_files.dart';
import '../data/models.dart';

/// The text a dragged quote becomes.
String quoteWithSource(String quote, Book book) {
  final author = book.author;
  return '“${quote.trim()}”\n— '
      '${author.isEmpty ? '' : '$author, '}${book.title}';
}

class QuoteDrag extends StatelessWidget {
  const QuoteDrag({
    super.key,
    required this.quote,
    required this.book,
    required this.child,
    this.files = const IncomingFiles(),
    this.systemHolds,
  });

  final String quote;

  /// Null when the book is no longer known: the quote can't be dragged then.
  final Book? book;
  final Widget child;
  final IncomingFiles files;

  /// iOS notices the held finger itself, and asks what's under it.
  final bool? systemHolds;

  @override
  Widget build(BuildContext context) {
    final book = this.book;
    if (book == null || quote.trim().isEmpty) return child;
    final text = quoteWithSource(quote, book);
    if (systemHolds ?? Platform.isIOS) {
      return Listener(
        onPointerDown: (_) => unawaited(files.dragText(text)),
        onPointerUp: (_) => unawaited(files.dragText(null)),
        onPointerCancel: (_) => unawaited(files.dragText(null)),
        child: child,
      );
    }
    return GestureDetector(
      onLongPress: () => unawaited(files.dragText(text)),
      child: child,
    );
  }
}
