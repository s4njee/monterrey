// The Continue reading widget on the home screen (backlog B12.7): what it
// shows, and the book to open when it's tapped. The widgets themselves are
// native: ContinueWidget.kt, and ios/ContinueWidget.
import 'dart:async';

import 'package:flutter/services.dart';

import 'session.dart';

class HomeWidget {
  HomeWidget([this._channel = const MethodChannel('dev.monterrey/widget')]);
  final MethodChannel _channel;

  Session? _shown;
  Map<String, Object?>? _last;

  /// Whether the widget was told [_last]: at the start it still shows what the
  /// app left there.
  bool _told = false;

  /// The book is read on: shows its new place. Nothing while the library is
  /// still loading.
  Future<void> placeChanged() async {
    if (_shown != null) await refresh();
  }

  /// Follows what's being read in [sessions]: the last one to have a book.
  void follow(List<Session> sessions) {
    for (final session in sessions) {
      session.continueReading.addListener(() {
        if (session.continueReading.value != null) {
          _shown = session;
        } else if (_shown == null || _shown == session) {
          _shown = null;
        } else {
          return;
        }
        unawaited(refresh());
      });
      session.private.addListener(() => unawaited(placeChanged()));
    }
  }

  /// Hands the widget the book as it is now, or nothing once signed out. A
  /// private book never shows there, unlocked or not: the home screen has no
  /// lock of the app's (B14.10).
  Future<void> refresh() async {
    final session = _shown;
    final book = session?.continueReading.value;
    Map<String, Object?>? shown;
    if (session != null && book != null && !session.private.isPrivate(book)) {
      final now = session.withLocalState(book);
      final cover = await session.cover(now);
      // Something else was opened, or signed out of, meanwhile.
      if (_shown != session || session.continueReading.value != book) return;
      shown = {
        'book': now.id,
        'title': now.title,
        'author': now.author,
        'percent': (now.progress * 100).round().clamp(0, 100),
        'cover': cover?.path,
      };
    }
    if (_told && _same(shown, _last)) return;
    _last = shown;
    _told = true;
    try {
      await _channel.invokeMethod<void>('show', shown);
    } on PlatformException {
      _told = false; // tried again next time
    } on MissingPluginException {
      // Tests, and the desktop builds used while developing.
    }
  }

  static bool _same(Map<String, Object?>? a, Map<String, Object?>? b) =>
      a == null || b == null ? a == b : a.keys.every((key) => a[key] == b[key]);

  /// Calls [open] with the book whose tap started the app, then with each one
  /// tapped.
  Future<void> listen(void Function(String book) open) async {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'open') open(call.arguments as String);
    });
    try {
      final book = await _channel.invokeMethod<String>('ready');
      if (book != null) open(book);
    } on MissingPluginException {
      // As above.
    }
  }

  void stop() => _channel.setMethodCallHandler(null);
}
