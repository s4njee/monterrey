# Spike: voices for read aloud, and books with sound

24 December 2026, for B15.5 and B15.6. “Not tried” means taken from documentation or source code.

## Which voices each client has

| Client | Voices | Goes on behind a locked screen |
|---|---|---|
| Web | The browser's Web Speech API. Chrome also lists voices that send the text to a server (`localService: false`); Cafe never offers them | Not promised by browsers, so the reader keeps the screen awake |
| Desktop, Linux | WebKitGTK 2.52 has no `speechSynthesis`. Cafe asks Speech Dispatcher, the service Orca uses, from Rust. It lists over 13,000 voices, most of them the same voice with a “+variant”; those are left out | Yes |
| Desktop, macOS and Windows | The web view's own `speechSynthesis` (not tried) | Yes (not tried) |
| App, EPUB | `flutter_readium`, which uses the system's voices and has lock screen controls | Yes (not tried) |
| App, PDF | `flutter_readium` can't read PDFs, so `BookVoice` in Swift and Kotlin speaks with the system's voices | Yes (not tried) |

`flutter_tts` with `audio_service` was looked at for the app's PDFs and dropped: they don't fit the way the
iPhone app takes in packages, and tie playing to the life of the Flutter engine.

Apple's voices go no faster than about twice the usual speed, so on an iPhone or iPad 2.5× and 3× in an
EPUB sound like 2×.

## Recorded narration

EPUB's media overlays (SMIL) pair each clip with an element of the page. No client's reader plays them as
they are, so Cafe reads the SMIL itself: `web/src/reader/narration.ts` and `app/lib/reader/narration.dart`,
with the same cases in `design/narration.json`.

- The server's Readium library replaced the SMIL links with a form of its own; Cafe turns that off.
- `flutter_readium` plays only the newer JSON form, and on Android nothing makes that from SMIL. The app
  plays the clips itself through `BookVoice`.

## Sound and film in the page

- WebKitGTK's player can't open the desktop's own address scheme. When a player fails, the web code
  fetches the file and gives it to the player from memory.
- Players ask for part of a file at a time. The server and desktop answer that from inside the EPUB
  without unpacking it, when the sound is stored uncompressed, as it nearly always is.
- On an iPhone, Readium's web view opens film full screen. The app allows it in the page instead.
