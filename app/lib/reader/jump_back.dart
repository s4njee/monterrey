import '../data/models.dart';
import '../data/reading_sync.dart';

/// Where the reader was before each jump, newest last, so "Back to page 45"
/// can return there, and again to the place before, like a browser (PR-6).
///
/// A jump is anything that isn't a page turn: a link in the book, a chapter
/// in Contents, a mark, a search result, the scrubber or Go to page.
class JumpBack {
  JumpBack({this.limit = 20});

  final int limit;
  final _places = <Json>[];

  bool get isEmpty => _places.isEmpty;

  /// The place "Back" returns to.
  Json? get target => _places.lastOrNull;

  /// Remembers [from] as a jump leaves it. The same page twice in a row is
  /// kept once.
  void left(Json? from) {
    if (from == null) return;
    final last = _places.lastOrNull;
    if (last != null && sameReadingPage(last, from)) return;
    _places.add(from);
    if (_places.length > limit) _places.removeAt(0);
  }

  /// The reader is on [here]: a place they've come back to by themselves is
  /// no longer offered.
  void arrived(Json here) {
    while (_places.isNotEmpty && sameReadingPage(_places.last, here)) {
      _places.removeLast();
    }
  }

  /// Takes the newest place to go back to.
  Json? take() => _places.isEmpty ? null : _places.removeLast();
}
