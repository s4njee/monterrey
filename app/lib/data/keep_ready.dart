// "Keep the next few ready" (backlog B12.4): the series, lists, collections and
// shelves whose next unread books come down on Wi-Fi as others are finished.
import 'models.dart';
import 'series.dart';

/// How many unread books are kept ready.
const readyCount = 3;

enum ReadyKind { series, list, collection, shelf }

/// Something whose next books are kept ready on this device.
class ReadySource {
  const ReadySource(this.kind, this.id, this.name);

  static ReadySource? fromJson(Json json) {
    final kind = ReadyKind.values.asNameMap()[json['kind']];
    final id = json['id'];
    if (kind == null || id is! String) return null;
    return ReadySource(kind, id, json['name'] as String? ?? '');
  }

  final ReadyKind kind;

  /// A series' or a list's id, a collection's name, or a shelf's query.
  final String id;
  final String name;

  Json get json => {'kind': kind.name, 'id': id, 'name': name};

  @override
  bool operator ==(Object other) =>
      other is ReadySource && other.kind == kind && other.id == id;
  @override
  int get hashCode => Object.hash(kind, id);
}

/// The [count] books to have here, from [books] in the order they're read: the
/// first that aren't finished or stopped, and the one being read besides. A
/// series goes on from the book opened last, so volumes skipped before it stay
/// skipped.
List<Book> booksToKeepReady(
  List<Book> books,
  ReadyKind kind, {
  int count = readyCount,
}) {
  bool done(Book b) => b.status == 'finished' || b.status == 'stopped';
  var from = 0;
  if (kind == ReadyKind.series) {
    final next = continueSeries(books);
    if (next == null) return const [];
    from = books.indexWhere((b) => b.id == next.id);
  }
  final seen = <String>{};
  final unread = [
    for (final book in books.skip(from))
      if (!done(book) && seen.add(book.id)) book,
  ];
  final reading =
      unread.isNotEmpty &&
      (unread.first.status == 'reading' || unread.first.progress > 0);
  return unread.take(reading ? count + 1 : count).toList();
}
