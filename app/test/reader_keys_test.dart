import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:monterrey/data/models.dart';
import 'package:monterrey/reader/reader_engine.dart';
import 'package:monterrey/reader/reader_keys.dart';

/// Keys, page turners and volume buttons (B5.1, B5.2).
void main() {
  ReaderCommand? press(
    LogicalKeyboardKey key, {
    bool rtl = false,
    KeyFocus focus = KeyFocus.page,
    bool shift = false,
    bool primary = false,
    bool alt = false,
    bool text = false,
  }) => readerCommand(
    key,
    rtl: rtl,
    focus: focus,
    shift: shift,
    primary: primary,
    alt: alt,
    text: text,
  );

  test('the arrows follow the book’s direction', () {
    const right = LogicalKeyboardKey.arrowRight;
    const left = LogicalKeyboardKey.arrowLeft;
    expect(press(right), ReaderCommand.forward);
    expect(press(left), ReaderCommand.back);
    expect(press(right, rtl: true), ReaderCommand.back);
    expect(press(left, rtl: true), ReaderCommand.forward);
  });

  test('a page turner’s keys and Space turn the same way in every book', () {
    for (final rtl in [false, true]) {
      for (final (key, command) in [
        (LogicalKeyboardKey.pageDown, ReaderCommand.forward),
        (LogicalKeyboardKey.pageUp, ReaderCommand.back),
        (LogicalKeyboardKey.arrowDown, ReaderCommand.forward),
        (LogicalKeyboardKey.arrowUp, ReaderCommand.back),
        (LogicalKeyboardKey.space, ReaderCommand.forward),
      ]) {
        expect(press(key, rtl: rtl), command);
      }
      expect(
        press(LogicalKeyboardKey.space, rtl: rtl, shift: true),
        ReaderCommand.back,
      );
    }
  });

  test('nothing but Esc and the search key gets out of a text field', () {
    for (final shortcut in readerShortcuts(rtl: false, text: true)) {
      final command = press(
        shortcut.key,
        focus: KeyFocus.typing,
        text: true,
        shift: shortcut.shift,
        primary: shortcut.primary,
      );
      expect(
        command,
        shortcut.primary && shortcut.command == ReaderCommand.search ||
                shortcut.command == ReaderCommand.close
            ? shortcut.command
            : null,
        reason: shortcut.name,
      );
    }
  });

  test('Space and Enter press the button that has the focus', () {
    expect(press(LogicalKeyboardKey.space, focus: KeyFocus.control), isNull);
    expect(press(LogicalKeyboardKey.enter, focus: KeyFocus.control), isNull);
    expect(
      press(LogicalKeyboardKey.arrowRight, focus: KeyFocus.control),
      ReaderCommand.forward,
    );
  });

  test('keys held with others are left to the system', () {
    expect(press(LogicalKeyboardKey.arrowRight, alt: true), isNull);
    expect(press(LogicalKeyboardKey.keyT, primary: true), isNull);
    expect(press(LogicalKeyboardKey.keyF), isNull);
    expect(press(LogicalKeyboardKey.keyF, primary: true), ReaderCommand.search);
  });

  test('? shows the list, however the layout reports it', () {
    expect(
      press(LogicalKeyboardKey.slash, shift: true),
      ReaderCommand.shortcuts,
    );
    expect(press(LogicalKeyboardKey.question), ReaderCommand.shortcuts);
    expect(press(LogicalKeyboardKey.slash), ReaderCommand.search);
  });

  test('no two shortcuts share a key, and every command has one', () {
    const aids = {
      ReaderCommand.rulerDown,
      ReaderCommand.rulerUp,
      ReaderCommand.roll,
    };
    for (final on in [false, true]) {
      final shortcuts = readerShortcuts(
        rtl: false,
        text: true,
        ruler: on,
        rolls: on,
      );
      expect({
        for (final s in shortcuts) (s.key, s.shift, s.primary),
      }, hasLength(shortcuts.length));
      // The ruler's and scrolling's only while they're on (B3.11).
      final commands = {
        for (final command in ReaderCommand.values)
          if (on || !aids.contains(command)) command,
      };
      expect({for (final s in shortcuts) s.command}, commands);
      // The lists show each command, once (Space and Shift+Space besides).
      expect({
        for (final s in shortcuts)
          if (s.listed) s.command,
      }, commands);
    }
  });

  test('volume down turns forward', () {
    expect(volumeTurn(LogicalKeyboardKey.audioVolumeDown), isTrue);
    expect(volumeTurn(LogicalKeyboardKey.audioVolumeUp), isFalse);
    expect(volumeTurn(LogicalKeyboardKey.audioVolumeMute), isNull);
  });

  test('a chapter runs over its sections; a book without any is one', () {
    final book = Book({
      'contents': [
        {'title': 'One', 'startPosition': 1, 'pages': 10, 'level': 0},
        {'title': 'One, part two', 'startPosition': 5, 'pages': 6, 'level': 1},
        {'title': 'Two', 'startPosition': 11, 'pages': 9, 'level': 0},
      ],
    });
    expect(chapterPages(book, 7, 19), (1, 10));
    expect(chapterPages(book, 11, 19), (11, 19));
    expect(chapterPages(Book({'contents': []}), 7, 19), (1, 19));
  });
}
