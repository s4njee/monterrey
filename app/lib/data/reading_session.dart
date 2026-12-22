// Time spent reading, for the reader's own statistics (backlog B10.9). The
// rules and their cases are shared with the web: design/reading-session.json.

const _idleSeconds = 300;
const _pageStep = 4;
const leastSessionSeconds = 10;

/// Time spent in a book on one day.
class Sitting {
  Sitting(this.id, this.day);
  final String id;
  final String day;
  double seconds = 0;
  int pages = 0;
}

/// Adds up sittings from page turns, told with the local day, the time in
/// seconds and the page.
class SessionClock {
  SessionClock(this.newId);

  final String Function() newId;
  final sittings = <Sitting>[];
  double? _at;
  int? _page;

  /// A page is shown. Without one, time only passes.
  void turn(String day, double at, [int? page]) {
    final before = _at;
    final last = _page;
    _at = at;
    _page = page ?? last;
    if (sittings.isEmpty || sittings.last.day != day) {
      sittings.add(Sitting(newId(), day));
    }
    if (before == null) return;
    final sitting = sittings.last;
    sitting.seconds += (at - before).clamp(0, _idleSeconds);
    final read = page != null && last != null ? page - last : 0;
    if (read > 0 && read <= _pageStep) sitting.pages += read;
  }

  /// Reading stops until the next turn: the time away doesn't count.
  void pause(String day, double at) {
    if (_at == null) return;
    turn(day, at);
    _at = _page = null;
  }
}

String localDay(DateTime time) =>
    '${'${time.year}'.padLeft(4, '0')}-${'${time.month}'.padLeft(2, '0')}-'
    '${'${time.day}'.padLeft(2, '0')}';
