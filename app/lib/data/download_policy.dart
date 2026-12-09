// What "Download next 3 in series" picks and what the storage limit removes
// (backlog A1.6, PAR-3), with the desktop's rules (desktop/core/src/server.rs).
import 'models.dart';

/// The next [count] books after [current] in its series, by series number: the
/// same series (any case), not finished, and not [skip]ped (here or queued).
List<Book> nextInSeries(
  Book current,
  Iterable<Book> candidates, {
  int count = 3,
  bool Function(Book)? skip,
}) {
  final index = current.seriesIndex;
  final series = current.series.toLowerCase();
  if (index == null || series.isEmpty) return const [];
  final seen = <String>{};
  final next = [
    for (final book in candidates)
      if (book.id != current.id &&
          seen.add(book.id) &&
          book.series.toLowerCase() == series &&
          (book.seriesIndex ?? double.negativeInfinity) > index &&
          book.status != 'finished' &&
          !(skip?.call(book) ?? false))
        book,
  ]..sort((a, b) => a.seriesIndex!.compareTo(b.seriesIndex!));
  return next.take(count).toList();
}

/// Downloaded books that are finished, oldest finished first.
List<Book> finishedFirst(Iterable<Book> downloaded) =>
    downloaded.where((book) => book.status == 'finished').toList()
      ..sort((a, b) => a.statusUpdatedAt.compareTo(b.statusUpdatedAt));

/// The downloads to delete to get under [limit] bytes (0: no limit): finished
/// books, oldest finished first. Unfinished books are never removed, so the
/// result may still leave the total over the limit.
List<Book> overLimit(List<Book> downloaded, int limit) {
  if (limit <= 0) return const [];
  var used = downloaded.fold(0, (sum, book) => sum + book.size);
  final remove = <Book>[];
  for (final book in finishedFirst(downloaded)) {
    if (used <= limit) break;
    remove.add(book);
    used -= book.size;
  }
  return remove;
}
