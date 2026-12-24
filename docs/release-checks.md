# Checks before a release

What to try by hand before a tag, because no automatic check sees it. CI has already run the test
suites, the readers in Chromium and WebKit with phone and tablet profiles, and the comparison of the
server's books with the desktop's. Copy the newest table under [Results](#results), date it, and fill it in as you go.

A device you don't have is written down as **not tried**, never left out. A failure becomes a story
in [backlog.md](../backlog.md) and is named in the table.

## Before you start

1. Start a new server from the release commit, on a temporary data folder, with the
   [difficult books](../tools/sample-library/README.md) and two or three novels you know:
   `make sample-library`, then `make server-dev`. Never use your own library: the checks hide,
   delete and replace books.
2. Make two accounts, an admin and a reader.
3. Install each app from the file people will download, over the last release where there is one.

## On every device

| | Do | It's right when |
|---|---|---|
| 1 | Install over the last release and open it | The sign-in, the downloads and the place in a book are still there |
| 2 | Open an EPUB, a PDF, a comic and a picture book, and turn ten pages in each | Pages turn at once, and nothing is cut off at an edge, a notch or a rounded corner |
| 3 | Mid-chapter, turn the device or resize the window five times, and open and close the settings | The sentence you were on is still on the page |
| 4 | Make a highlight with a note, and a bookmark | They're there after closing the book |
| 5 | Open the same book on another device | It offers the place, and it's the same sentence at another text size. The highlight, note and bookmark arrive |
| 6 | Change the font, size, margins and page colour | The page follows, and so does the next book |
| 7 | Open a file from `Broken` | It says what's wrong with the file, and the app carries on |

## And on each kind

**iPad, iPad mini, iPhone, Android tablet and phone**

- Download a novel, a PDF and a comic. Read each in airplane mode, then reconnect: the places are sent.
- Tap the left and right edges, then the middle: back, forward, and the controls.
- Lock the rotation in the reader and turn the device. Leave it: the rest of the app turns again.
- Change the brightness in the reader and leave it: the device's own is back.
- Swipe the app away with a book open, and open it again: the book is where it was.
- On a tablet, turn it sideways: two pages, and a book's details beside the library.
- On an iPad, use the reader beside another app, in Split View and in a small window. The window's own
  buttons, top left, don't cover Back, and it goes between one and two pages as it's resized. On
  Android, do the same in split screen (B5.6).
- With a keyboard case, type a sentence with t, b, n, a, l and spaces in Search and in a note: nothing
  else happens. Then turn pages with the arrows and with a Bluetooth remote. On an iPad, hold Command:
  the shortcuts are listed (B5.1).
- In a PDF, pinch, double-tap and drag the page, and read a page of two columns held upright (B6.2).
- In a PDF, select a line with a finger, highlight it, add a note, and tap the highlight (B6.6).
- On an iPad mini held upright, scroll a webtoon quickly: say if the picture leans enough to matter
  (B8.2).

**Browsers:** Safari on an iPhone and an iPad, Chrome on Android, and two on a computer

- The browser's bars hide and return without covering the page or its controls.
- A double tap or a long press doesn't zoom or select when you meant to turn the page.
- Read a downloaded book with the network off, where the server has https.

**Desktop:** each system it ships for

- Open a book from the file manager with the app closed, and again with it open.
- Install and uninstall leave your books alone. The icons are right in the launcher and the dock.
- On macOS and Windows, run the [typography checks](../desktop/TYPOGRAPHY-QA.md).

**The app and the desktop together:** the steps in
[desktop/README.md](../desktop/README.md#checking-parity-with-the-app), against the same server. They
end by bringing **Where Cafe stands** in the backlog up to date.

**The server**

- Update a copy of the last release's data folder to this one, then go back with the command its log gives.
- Start the published image from the README's quick start, on Intel and on ARM.
- [Measure it beside Kavita](kavita-comparison.md#repeating-it), and add the dated tables there.

## Results

Copy this table for each release or candidate. In each cell: ✅, the number of the check that failed
and its story, or "not tried".

### No release checked yet

| Where | Version of the system | Every device, 1–7 | Its own checks | Notes |
|---|---|---|---|---|
| iPad Air | | not tried | not tried | |
| iPad mini | | not tried | not tried | |
| iPhone | | not tried | not tried | |
| Android tablet | | not tried | not tried | |
| Android phone | | not tried | not tried | |
| Safari on iPhone and iPad | | not tried | not tried | |
| Chrome on Android | | not tried | not tried | |
| Browser on a computer (1) | | not tried | not tried | |
| Browser on a computer (2) | | not tried | not tried | |
| Desktop, Linux | | not tried | not tried | |
| Desktop, macOS | | not tried | not tried | |
| Desktop, Windows | | not tried | not tried | |
| App and desktop together | | | not tried | |
| Server: update and back | | | not tried | |
| Server beside Kavita | | | not tried | [24 December 2026](kavita-comparison.md), before a release |
