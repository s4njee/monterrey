# Accessibility

Cafe is meant to work with a screen reader, by keyboard alone, and in large text. This page says how
each client is checked, and has the steps to check it on real devices.

## What the tests hold

| Client | Command | What fails it |
|---|---|---|
| Web | `make web-accessibility` | A page, reader or panel that misses WCAG 2.2 AA in light, dark or a page colour; focus that can't be seen; anything cut off at 320 pixels; read aloud that doesn't mark sentences or turn pages; a book's sound or film that doesn't play |
| App | `cd app && flutter test test/accessibility_test.dart` | A screen with a control that has no name or value, or with something cut off on a 320 × 568 phone or at 200% text; pages a screen reader can't turn |
| Desktop | `desktop/tools/orca-smoke-linux.sh` | Orca not reading the installed Linux app |

The words of a book aren't checked. Their markup is the publisher's.

## The walk-through: find, open and read a book

Do this on a real device before a release. Look away from the screen, and write down the device, the
system's version and anything that needed sight.

1. Turn the screen reader on: VoiceOver on an iPhone, iPad or Mac, TalkBack on Android, Narrator on
   Windows, NVDA with Firefox.
2. Open Cafe. Move to the library's **Search** and type part of a title. The results are read with
   their title and author.
3. Open a book. Its page says the title, the author and how far you are. Choose **Read** or
   **Continue**.
4. In the reader, move to **Next page** and choose it. The new page's number is said. Do it for three
   pages and for one chapter's end.
5. Move into the page and have the text read.
6. Open **Contents** and go to another chapter. Close it: you're back on the control that opened it.
7. Open the reading settings. Change the text size and the page colour. Each says its name and its new
   value.
8. Add a bookmark, find it in the list, and go back to it.
9. Choose **Read aloud**, then pause, change the speed and stop. The screen reader and the book's voice
   shouldn't talk over each other for longer than a control's name.
10. Go back to the library. The book is under **Continue reading** with its new place.

Then turn the system's text to 200% (on an iPhone, Accessibility → Display & Text Size → Larger Text) and
open the library, a book's page, the reader and Settings. Nothing should be cut off.

### Read aloud and sound

- **Phone, locked:** start read aloud in an EPUB and lock the screen. It goes on, into the next chapter
  too. Pause and go on from the lock screen, and with the button on a headset. Do the same with a PDF.
- **Calls and other sound:** a call or an alarm pauses it. Pulling the headphones out does too.
- **Sleep timer:** set 5 minutes. It stops by itself.
- **Narrated EPUB:** make `sound-and-film.epub` with `tools/sample-library/make_fixtures.py`. Read aloud
  plays its recording and marks the words. The sound and the film play on the page, without
  going full screen, and stop when you turn to another chapter.

## Where it stands

| | Checked | Still to do |
|---|---|---|
| Web | Tests in Chromium | VoiceOver in Safari on an iPad, NVDA in Firefox |
| App | Tests | VoiceOver, TalkBack, a small phone, sound with the screen locked |
| Desktop, Linux | Orca 46 in the real window, 24 December 2026: EPUBs, PDFs, comics, Settings, themes, read aloud, books with sound | |
| Desktop, macOS and Windows | | VoiceOver, Narrator, read aloud, books with sound |

## Orca and WebKitGTK

These come from Orca and WebKitGTK, and Cafe can't change them:

- Orca takes single letters for moving about, even in a text field. **Orca+Z** turns that off, so you can
  type and use Cafe's one-letter keys, such as R for read aloud.
- Orca doesn't read the choices in an open list. It reads the one chosen when the list closes.
- Orca 46 doesn't speak messages that appear by themselves, such as “Bookmark added”.
