# Two books at once in the app (B5.7)

*24 December 2026.* Can the app have two windows, each with its own book and place? **Not yet, on
either system.** The first half, on an Android emulator, is from 21 December. The rest comes from
Flutter's documentation and the code of flutter_readium 0.10.1; nothing was run on an iPad.

| | A second window | A second book in it |
|---|---|---|
| iPadOS | Flutter "doesn't fully support multiple scenes yet, but support is in progress" ([UIScene adoption](https://docs.flutter.dev/release/breaking-changes/uiscenedelegate)). The app keeps `UIApplicationSupportsMultipleScenes` off | No: the plugin keeps itself in `FlutterReadiumPlugin.instance`, with one `currentPublication` and one `currentReaderView` |
| Android | Works: a second window opened with its own library | No: the plugin's `ReadiumReader` is a single `object` with one publication. Opening an EPUB in the second window left the first one blank |

Comics are drawn by the app and don't share the plugin's limit, but a window that takes only comics
isn't worth having. Two comics at once weren't tried.

Our own code would need changing too. On iPadOS the keys, the PDF pages, the widget and files from
other apps each go through one shared object (`ReaderKeys.shared` and the like), so they'd need to
know which window they're for.

**Meanwhile**, the web reader opens a second book in a browser beside the app, and both places sync.

**Look again when** Flutter's page above no longer says support is in progress, and flutter_readium
can open two publications. Asking its maintainers for the second is the first step: it changes most
of the plugin, so it isn't a small patch to send.
