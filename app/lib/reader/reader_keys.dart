import 'package:flutter/services.dart';

/// What a key does in the reader (backlog B5.1). The letters are the web
/// reader's (web/src/reader/ReaderShell.tsx).
enum ReaderCommand {
  forward('Next page'),
  back('Previous page'),
  rulerDown('Reading ruler down'),
  rulerUp('Reading ruler up'),
  roll('Start or pause scrolling'),
  chapterStart('Start of the chapter'),
  chapterEnd('End of the chapter'),
  goToPage('Go to a page'),
  search('Search in the book'),
  contents('Contents'),
  bookmarks('Bookmarks'),
  notes('Notes'),
  bookmark('Add or remove a bookmark'),
  aloud('Read aloud, or pause'),
  settings('Reading settings'),
  theme('Next page colour'),
  larger('Larger text'),
  smaller('Smaller text'),
  usualSize('Usual text size'),
  controls('Show or hide the controls'),
  close('Close the panel'),
  shortcuts('Keyboard shortcuts');

  const ReaderCommand(this.label);

  /// Said in the list of shortcuts.
  final String label;

  /// Goes on while the key is held.
  bool get turns =>
      this == forward || this == back || this == rulerDown || this == rulerUp;
}

/// A key on its own, or with Shift, or with Ctrl (Command on an iPad).
class ReaderShortcut {
  const ReaderShortcut(
    this.key,
    this.name,
    this.command, {
    this.shift = false,
    this.primary = false,
    this.listed = true,
  });

  final LogicalKeyboardKey key;

  /// What the key is called, in the list and to the system.
  final String name;
  final ReaderCommand command;
  final bool shift;

  /// With Ctrl, or Command on an iPad.
  final bool primary;

  /// Whether the lists of shortcuts show it; the rest do the same as another.
  final bool listed;

  /// As the system's list wants it (MainActivity.kt, AppDelegate.swift).
  Map<String, Object> toMap() => {
    'key': name,
    'shift': shift,
    'primary': primary,
    'title': listed ? command.label : '',
    'command': command.name,
  };
}

/// Every key the reader takes, the right way round for the book: in a
/// right-to-left one, the left arrow turns forward. Page-turner remotes send
/// arrows or Page Up and Page Down. [text] is for books whose text can change
/// size, [ruler] for one with the reading ruler on, and [rolls] for one that
/// scrolls by itself.
List<ReaderShortcut> readerShortcuts({
  required bool rtl,
  bool text = false,
  bool ruler = false,
  bool rolls = false,
}) => [
  ReaderShortcut(
    LogicalKeyboardKey.arrowRight,
    'Right',
    rtl ? ReaderCommand.back : ReaderCommand.forward,
  ),
  ReaderShortcut(
    LogicalKeyboardKey.arrowLeft,
    'Left',
    rtl ? ReaderCommand.forward : ReaderCommand.back,
  ),
  ReaderShortcut(
    LogicalKeyboardKey.arrowDown,
    'Down',
    ruler ? ReaderCommand.rulerDown : ReaderCommand.forward,
    listed: ruler,
  ),
  ReaderShortcut(
    LogicalKeyboardKey.arrowUp,
    'Up',
    ruler ? ReaderCommand.rulerUp : ReaderCommand.back,
    listed: ruler,
  ),
  const ReaderShortcut(
    LogicalKeyboardKey.pageDown,
    'Page Down',
    ReaderCommand.forward,
    listed: false,
  ),
  const ReaderShortcut(
    LogicalKeyboardKey.pageUp,
    'Page Up',
    ReaderCommand.back,
    listed: false,
  ),
  ReaderShortcut(
    LogicalKeyboardKey.space,
    'Space',
    rolls ? ReaderCommand.roll : ReaderCommand.forward,
  ),
  const ReaderShortcut(
    LogicalKeyboardKey.space,
    'Space',
    ReaderCommand.back,
    shift: true,
  ),
  const ReaderShortcut(
    LogicalKeyboardKey.home,
    'Home',
    ReaderCommand.chapterStart,
  ),
  const ReaderShortcut(LogicalKeyboardKey.end, 'End', ReaderCommand.chapterEnd),
  const ReaderShortcut(LogicalKeyboardKey.keyG, 'G', ReaderCommand.goToPage),
  const ReaderShortcut(
    LogicalKeyboardKey.keyF,
    'F',
    ReaderCommand.search,
    primary: true,
  ),
  const ReaderShortcut(
    LogicalKeyboardKey.slash,
    '/',
    ReaderCommand.search,
    listed: false,
  ),
  const ReaderShortcut(LogicalKeyboardKey.keyT, 'T', ReaderCommand.contents),
  const ReaderShortcut(LogicalKeyboardKey.keyB, 'B', ReaderCommand.bookmarks),
  const ReaderShortcut(
    LogicalKeyboardKey.keyD,
    'D',
    ReaderCommand.bookmark,
    primary: true,
  ),
  const ReaderShortcut(LogicalKeyboardKey.keyN, 'N', ReaderCommand.notes),
  const ReaderShortcut(LogicalKeyboardKey.keyR, 'R', ReaderCommand.aloud),
  const ReaderShortcut(LogicalKeyboardKey.keyA, 'A', ReaderCommand.settings),
  const ReaderShortcut(LogicalKeyboardKey.keyL, 'L', ReaderCommand.theme),
  if (text) ...const [
    ReaderShortcut(
      LogicalKeyboardKey.equal,
      '=',
      ReaderCommand.larger,
      primary: true,
    ),
    // Where + needs Shift.
    ReaderShortcut(
      LogicalKeyboardKey.equal,
      '=',
      ReaderCommand.larger,
      shift: true,
      primary: true,
      listed: false,
    ),
    ReaderShortcut(
      LogicalKeyboardKey.minus,
      '-',
      ReaderCommand.smaller,
      primary: true,
    ),
    ReaderShortcut(
      LogicalKeyboardKey.digit0,
      '0',
      ReaderCommand.usualSize,
      primary: true,
    ),
  ],
  const ReaderShortcut(
    LogicalKeyboardKey.enter,
    'Enter',
    ReaderCommand.controls,
  ),
  const ReaderShortcut(LogicalKeyboardKey.escape, 'Esc', ReaderCommand.close),
  const ReaderShortcut(
    LogicalKeyboardKey.slash,
    '/',
    ReaderCommand.shortcuts,
    shift: true,
  ),
];

/// Where the keyboard's focus is, which decides what the keys do.
enum KeyFocus {
  /// The page, or nothing in particular.
  page,

  /// A button or another control: Space and Enter press it.
  control,

  /// The panel beside the page: the keys move about in it.
  panel,

  /// A text field, the app's or one in the book's page: everything typed goes
  /// there.
  typing,
}

/// What [key] does, or null to leave it alone.
ReaderCommand? readerCommand(
  LogicalKeyboardKey key, {
  required bool rtl,
  required KeyFocus focus,
  bool shift = false,
  bool primary = false,
  bool alt = false,
  bool text = false,
  bool ruler = false,
  bool rolls = false,
}) {
  if (alt) return null;
  // Some layouts say what Shift made of the key.
  if (key == LogicalKeyboardKey.question) {
    key = LogicalKeyboardKey.slash;
    shift = true;
  }
  if (key == LogicalKeyboardKey.numpadEnter ||
      key == LogicalKeyboardKey.select) {
    key = LogicalKeyboardKey.enter; // the middle button of a remote
  }
  key = switch (key) {
    LogicalKeyboardKey.add ||
    LogicalKeyboardKey.numpadAdd => LogicalKeyboardKey.equal,
    LogicalKeyboardKey.numpadSubtract => LogicalKeyboardKey.minus,
    LogicalKeyboardKey.numpad0 => LogicalKeyboardKey.digit0,
    _ => key,
  };
  final command =
      readerShortcuts(rtl: rtl, text: text, ruler: ruler, rolls: rolls)
          .where(
            (s) => s.key == key && s.shift == shift && s.primary == primary,
          )
          .firstOrNull
          ?.command;
  if (command == null) return null;
  // Esc closes the panel from anywhere, and Ctrl+F searches from anywhere, as
  // on the web. The rest with Ctrl leave a text field to its own keys.
  if (command == ReaderCommand.close ||
      primary &&
          (focus != KeyFocus.typing || command == ReaderCommand.search)) {
    return command;
  }
  return switch (focus) {
    KeyFocus.page => command,
    KeyFocus.control =>
      key == LogicalKeyboardKey.space || key == LogicalKeyboardKey.enter
          ? null
          : command,
    KeyFocus.panel || KeyFocus.typing => null,
  };
}

/// Which way a volume button turns the page on Android (B5.2): down, the lower
/// one, turns forward.
bool? volumeTurn(LogicalKeyboardKey key) => switch (key) {
  LogicalKeyboardKey.audioVolumeDown => true,
  LogicalKeyboardKey.audioVolumeUp => false,
  _ => null,
};

/// Tells the system which keys the reader takes: it lists them (Android's
/// shortcut list, or holding Command on an iPad), and an iPad sends them here
/// even when the book's own page has the keyboard.
class SystemShortcuts {
  static const _channel = MethodChannel('dev.monterrey/keys');

  String _sent = '';

  /// Shows [shortcuts]; none when no book is in front. [run] is called for the
  /// ones an iPad handles.
  Future<void> show(
    List<ReaderShortcut> shortcuts,
    void Function(ReaderCommand command) run,
  ) async {
    _channel.setMethodCallHandler((call) async {
      final command = ReaderCommand.values.asNameMap()[call.arguments];
      if (call.method == 'command' && command != null) run(command);
    });
    final list = [for (final shortcut in shortcuts) shortcut.toMap()];
    if ('$list' == _sent) return;
    _sent = '$list';
    try {
      await _channel.invokeMethod<void>('show', list);
    } on MissingPluginException {
      // Tests, and platforms with no such list.
    }
  }

  Future<void> clear() async {
    _channel.setMethodCallHandler(null);
    _sent = '';
    try {
      await _channel.invokeMethod<void>('show', const <Object>[]);
    } on MissingPluginException {
      // As above.
    }
  }
}
