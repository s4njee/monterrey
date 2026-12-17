# Cafe backlog

This is the main backlog for **Cafe** (code name Monterrey): the server, the web reader, the
Flutter app and the desktop app. It replaces the twelve older ones, now in
[docs/legacy](docs/legacy/), and adds what's missing for a full-featured reader of ebooks and
comics.

**The first release comes first.** [backlog-v1.md](backlog-v1.md) is the short list of what
must be done before anyone else installs Cafe. It narrows stories from here and adds a few of
its own. Until v1 ships, work from that file.

The goal: **open any DRM-free book, comic or manga on any device, read it comfortably, find your
place and your notes everywhere, and keep a large library in order.** It should work without an
account on someone else's server.

## How to read this

- **Stories** are `B<epic>.<number>`. "Was" names the old stories a story replaces. Their full
  text, evidence and status reports are in [docs/legacy](docs/legacy/), and code comments still
  cite those old ids. `desktop SRV-4` means the desktop production backlog's SRV-4, because the
  server backlog has its own.
- **New** marks work that no older backlog had.
- **Priority:** P0 comes before recommending Cafe to anyone, P1 is needed for a full-featured
  reader, and P2 is nice to have.
- **Size:** S, M and L are relative. S is one small change, M is several connected ones, and L
  should be split into steps before starting.
- **Today** describes the code on 15 December 2026, including uncommitted work. It was checked by
  reading the code. Nothing was built or run for it.
- **When a story is finished,** tick its boxes and add one line saying what was checked and where.
  Reader-facing work says which clients it covers. The other definitions of done are in
  [plan.md](plan.md#4-cross-cutting-definition-of-done).

## Where Cafe stands

✅ works · ◐ partly · — missing

| Capability | App | Web | Desktop | Open work |
|---|:---:|:---:|:---:|---|
| EPUB, fixed-layout EPUB, PDF, CBZ, CBR | ✅ | ✅ | ✅ | |
| CB7, CBT, folders of images | — | — | ✅ | B8.6 |
| MOBI, AZW3, FB2, TXT, Markdown | — | — | — | B11.4, B11.5 |
| Open a file without a server | — | — | ✅ | B11.3 |
| Themes, warmth, fonts, margins, line spacing | ✅ | ✅ | ✅ | B3.1 |
| Letter, word and paragraph spacing, presets, own fonts | — | — | ✅ | B3.2, B3.9 |
| Two-page spreads | ✅ | ✅ | ✅ | B3.10, B8.8 |
| Highlights and notes in EPUBs | ✅ | ✅ | ◐ new ones stay on this device | B7.6 |
| Highlights in PDFs | — | — | ◐ this device only | B6.5, B6.6 |
| Bookmarks and page notes | ✅ synced | — | ◐ this device only | B4.2 |
| Footnotes in place, Back after a jump, image viewer | ✅ | — | — | B4.1 |
| Printed page numbers | ◐ | — | — | B4.1, B4.3 |
| Search in EPUBs and PDFs | ✅ | ✅ | ✅ | |
| Notes from every book on one page | ✅ | — | — | B7.1 |
| Comic fit choices, thumbnail grid | — | ✅ | ✅ | B8.1, B8.3 |
| Next issue at the end of a comic | — | — | ◐ same folder | B10.2 |
| Browse by decade | — | ✅ | ✅ | B9.2 |
| Series pages, filters, editing metadata | — | — | ◐ filters and edits for local books | B10.1, B10.4, B10.5 |
| Read aloud | — | — | — | B15.5 |
| Offline reading | ✅ | — | ✅ | B12.1 |
| Keyboard | — | ✅ | ✅ | B5.1 |
| OPDS catalogs from other servers | — | — | ✅ | B13.3 |

**The server** has accounts, per-library access, sync, full-text search, OPDS, nightly backups,
disk limits and, in uncommitted work, libraries set up in the browser and a published image
workflow. It has no series records, invites, single sign-on, reading lists or resumable uploads.

**Releases:** there is no release of any part yet. The public repository's last CI run
(9 December) failed.

---

## Order of work

| Milestone | What it gives you | Stories |
|---|---|---|
| **1. Safe to rely on** | Installs that last, green CI, checked on real devices, no known way to lose a place or a key | B1.1–B1.4, B2.1–B2.3, B5.5, B6.1, B13.1, B14.4, B16.1 |
| **2. A reader that feels finished** | The same reading tools on every client, quick and accessible | B3.3, B4.1, B4.2, B5.1, B8.1, B8.4, B15.1, B15.2, B16.3–B16.6 |
| **3. A library for comics and series** | Series, what's next, large uploads and big libraries | B10.1, B10.2, B11.1, B16.11, then B10.3–B10.7, B8.2, B8.3, B8.8, B9.1, B9.2 |
| **4. Full-featured** | The remaining P1s: read aloud, PDF highlights, offline web, opening files without a server, catalogs, invites, macOS and Windows | All other P1 stories |
| **5. Extras** | Conversion, online metadata, editing, statistics, panel view | P2 stories |

Within a milestone, do measurements and spikes first, because they reorder the rest. B16.1 decides
which performance work matters. B5.5 decides six other stories at once.

---

## Epic 1 — Releases people can install

**B1.1 — Green CI (P0, S)** · New · *done as [L1.2](backlog-v1.md#area-1--land-the-work)*
The public repository's run of 9 December failed in two jobs: the Go tests (`httpapi`,
`library` and `rwpm`) and the desktop's `cargo fmt --check`. The Docker job was skipped.
- [x] Every CI job passes on GitHub, and a failing job blocks a merge.
- [x] The desktop job's first hosted run sets the memory limits that were only measured on the
  owner's machine. *(Was desktop PERF-1, CI-1, LIC-1.)*

*Done 16 December 2026:* see L1.2 in backlog-v1.md for what was checked and where.

**B1.2 — The first published server image (P0, S)** · was SRV-1
- [x] Commit the work, push the first `v*` tag, and make the package public.
  *17 December 2026:* `v1.0.0-rc.1` published `ghcr.io/s4njee/cafe:1.0.0-rc.1` (amd64 and
  arm64). It is public and pulls without signing in.
- [ ] Follow the README's quick start on a clean machine, on Intel and on ARM.

**B1.3 — An app install that lasts (P0, M)** · was A1.2, PR-1, S6.3.1, S6.3.2
Today an iPad build from the free Apple team stops opening after 7 days. Android release builds
are signed with the debug key.
- [ ] **iPad and iPhone:** choose between a paid Apple Developer account (TestFlight) and a weekly
  rebuild. Write the choice and its steps in [deploy.md](deploy.md).
- [ ] **Android:** CI builds an APK signed with a real key. Installing it over an older one keeps
  downloads and the sign-in.
- [ ] Moving from a debug-signed build to the new key is documented, since Android requires
  removing the old app first.

**B1.4 — A signed Linux desktop release (P0, M)** · was desktop PKG-1, REL-1, S5, SD4.1
The four packages pass offline on X11 and Wayland from a candidate build. The signing scripts are
rehearsed with a throwaway key.
- [ ] Create the production signing key, build from the release commit, and publish the tag with
  checksums and signatures.
- [ ] On a real desktop, check the launcher and dock icons, opening from a file manager, and the
  Flatpak's file dialog.

**B1.5 — The desktop on macOS (P1, M)** · was desktop MAC-1, MAC-2, S8, SD4.2
A universal `.dmg` builds and renders all four formats, with an ad-hoc signature.
- [ ] Signed with a Developer ID, notarized, and opened by Gatekeeper on a clean Mac.
- [ ] Checked on macOS 15, the stated minimum: install, file picker, drag and drop, Keychain,
  menus, and Finder opening a book while the app is closed and while it's running.
- [ ] Find out why a warm EPUB launch didn't update its last-opened time.

**B1.6 — The desktop on Windows (P1, L)** · was desktop WIN-1, WIN-2
An unsigned `.msi` builds in CI, and the program itself read all four formats on Windows 11.
- [ ] The installed `.msi` passes the offline checks in
  [desktop/README.md](desktop/README.md#windows-preview), including Explorer launches and long
  paths.
- [ ] Without WebView2 and without a network, the installer says plainly what to do.
- [ ] The installer and program are signed, and SmartScreen's behaviour is written down.

**B1.7 — Desktop updates (P1, M)** · was desktop UPD-1, SD4.3 · after B1.5, B1.6
- [ ] Linux updates through its package manager or Flatpak. macOS and Windows use signed updates.
- [ ] Checking for updates is off until the reader turns it on. A failed update leaves the old
  version working.

**B1.8 — Safe server updates (P1, S)** · was SRV-3, S6.1.2
The server already refuses a database from a newer version.
- [ ] Before a migration, the server backs up the database and logs where. A failed migration
  leaves the database as it was and says how to go back.
- [ ] Admin shows when a newer release exists, with its notes. The daily check can be turned off.
- [ ] Release notes put breaking changes first.

**B1.9 — "Please update" instead of odd failures (P1, S)** · was V1.10, PAR-2, S6.1.2
- [ ] The app and the desktop send their version. The server answers `426` when a client is too
  old, and the client says to update.

**B1.10 — Backups off the machine (P1, S)** · was V1.1
Nightly backups stay on the same disk as the database.
- [ ] `MONTERREY_BACKUP_COMMAND` runs after each backup, for example to copy it to a bucket or
  another computer. A failure shows in Admin.

---

## Epic 2 — Proven on real devices

**B2.1 — A first evening on real tablets and phones (P0, M)** · was A1.1, PR-2, S2.0.1, C1.5, C2.1, A1.4, A1.6
Today the app has run on emulators, simulators and one iPad Air. It hasn't run on an iPad mini, an
iPhone or a physical Android device. Whatever breaks becomes a story here.
- [ ] **On each device:** sign in at home and away; download a novel, a PDF and a comic; read each
  for 15 minutes in airplane mode with a highlight, a note and a bookmark; reconnect and find
  them on another device.
- [ ] **What the simulators couldn't show:** the rotation lock against a real turn, on an iPad and
  on Android 15 or older; brightness down and back; the battery level; the screen sleeping
  10 minutes after the last turn; Look up on iOS.
- [ ] **On an iPad:** two pages in landscape, the side panels, Book Detail beside the library, AVIF
  comics streamed and downloaded, one book per issue, and background downloads that resume.

**B2.2 — A short checklist before each release (P0, S)** · was TAB-22, PAR-7, desktop TXT, EPUB-3
- [ ] One checklist covers an iPad, an iPad mini, an iPhone, an Android tablet and phone, two
  browsers, and the desktop on each system it ships for. Results go in a dated table in
  `docs/release-checks.md`.
- [ ] It includes the app and the desktop signed in to one server, as in
  [desktop/README.md](desktop/README.md#checking-parity-with-the-app), and the
  [typography checks](desktop/TYPOGRAPHY-QA.md) on macOS and Windows.

**B2.3 — The place never moves (P0, S)** · was TAB-21, R3.3
- [ ] An automated test opens an EPUB mid-chapter, then rotates, resizes and opens the sidebar
  20 times. It ends in the paragraph where it started.
- [ ] A PDF, a comic and a fixed-layout EPUB end on the same page, or the spread that holds it.

**B2.4 — The same sentence on another device (P1, S)** · was R6.2, A1.1, desktop SRV-4, SD0.2, SD2.3
- [ ] A position saved on a real iPad opens at the same sentence on the desktop, the web and
  Android, and back, with a different text size on each.

**B2.5 — A reference library of difficult books (P1, M)** · was R9.1, PR-13
`tools/sample-library` has fixtures for right-to-left, fixed layout, MathML, SVG and wide tables.
- [ ] Add poetry, footnotes in both EPUB styles, vertical Japanese, Greek and Cyrillic, a webtoon,
  a manga with spreads, a CB7, a two-column PDF and a scanned one. Each has a note on what to
  look for.
- [ ] Open a real publisher's textbook on the iPad and on Android.

**B2.6 — Pictures of every setting (P2, M)** · was R9.2, S5.2.1
- [ ] An automated run opens the reference books at three sizes, in every font, three margins and
  both light and dark, and compares the screenshots with approved ones.
- [ ] Golden tests cover each app screen in both themes, at tablet and phone size.

**B2.7 — Do the defaults hold up? (P1, S)** · was R9.3, PR-15
- [ ] Three people read for 20 minutes on a phone, a tablet and a laptop without opening settings.
  Anything two of them wanted to change becomes a new default.
- [ ] The default size and margins suit an iPad mini in portrait.

**B2.8 — Phone and tablet browsers (P1, M)** · was SRV-21, S4.5.2
- [ ] The library and readers work in Safari on an iPhone, iPad and Mac, and in Chrome on Android:
  safe areas, browser toolbars that hide, the app's tap zones, and no accidental zoom or
  selection.
- [ ] Playwright runs the same flows with iPhone and iPad profiles in CI.

**B2.9 — The server and desktop agree on every book (P1, M)** · was desktop EPUB-2, SD1.2.1
- [ ] CI compares the manifests both produce for the sample EPUBs, against a running server.

---

## Epic 3 — Pages and type

**B3.1 — The book's own design, and a system font (P1, M)** · was R2.2
Today there are four bundled fonts plus "Book's own", and Literata with the publisher's styles off
is the default.
- [ ] Decide whether a book's own font becomes the default (see [Decisions](#decisions-needed)).
- [ ] Add a **System** font. Grey out "Book's own", with the reason, when a book names no font.
- [ ] Text in a script the font lacks falls back per character, with no empty boxes.

**B3.2 — Finer type controls in the app and on the web (P1, M)** · was R1.3, R1.4, R2.4, R2.5, R7.3, TXT-2, TXT-8
The desktop has letter, word and paragraph spacing and named presets. The app and web have line
spacing, justification and hyphenation.
- [ ] The desktop's spacing controls and presets work in the app and on the web, and sync.
- [ ] An **Easier to read** preset sets Atkinson Hyperlegible, wider spacing and no justification.
- [ ] Bold Text on iOS and Android is followed, with a switch, using real bold weights.
- [ ] Reset asks first when it would change more than three choices.
- [ ] The web says when a book's own styles can't be switched off.

**B3.3 — Clean pages, whole tables (P0, M)** · was R3.2, PR-10, SRV-14
On tablets, Readium turns a wide table into one cell per line, and long lines of code wrap.
- [ ] Wide tables and code scroll sideways in the app and on the web, from one shared stylesheet.
- [ ] Headings don't end a page, and single lines aren't stranded where the engine allows it.
- [ ] Pictures fit the page whole, with their captions where possible. SVG figures open full
  screen like other images.

**B3.4 — Right-to-left and vertical books in the app (P1, L)** · was R3.4, F1.2
The web and the desktop passed the Linux checks for Arabic and vertical Japanese.
- [ ] Arabic, Hebrew and vertical Japanese books read and turn the right way on iOS and Android.
- [ ] Right-to-left fixed-layout books show paired pages on Android, where they show one today.

**B3.5 — Fixed-layout zoom that stays (P2, M)** · was R3.5, F1.2
- [ ] The app can fit a fixed-layout page to the width, and remembers its zoom per book, as the web
  does. Checked on iOS.

**B3.6 — Settings for one book (P2, M)** · was S5.1.1
The desktop separates this book from the defaults.
- [ ] In the app and on the web, "Use for this book only" keeps a size, font or theme for one book
  and syncs it. Reset returns it to your defaults.

**B3.7 — Change the text size without opening settings (P1, S)** · was R1.5, PR-18
- [ ] A pinch on an EPUB page, or Ctrl and the plus or minus key on the web, changes the size one
  step and keeps your place. A small label shows the new size.

**B3.8 — Page colours of your own, and by time of day (P2, M)** · was SRV-18, THM-3 · partly new
The desktop has palettes you can edit and share.
- [ ] Custom page and text colours work in the app and on the web, warn about poor contrast, and
  sync.
- [ ] *New:* a schedule changes the page theme and warmth at set times or at sunset. Sunset uses a
  place you choose, never your location.

**B3.9 — Fonts of your own (P2, M)** · was SRV-18, TXT-7
- [ ] An admin uploads a font (TTF, OTF or WOFF2), and it appears in the web and app font lists.
  The app downloads it once for offline use.

**B3.10 — Better choices on small tablets (P1, S)** · was PR-15, R2.3
- [ ] Decide the width below which **Pages: Auto** keeps one page, so an iPad mini held sideways
  doesn't get two narrow columns. The web follows the same rule.
- [ ] Normal margins hold about 66 characters at larger sizes on the iPad, where they run short.

**B3.11 — Reading aids (P2, M)** · New
- [ ] A reading ruler dims the page except for a band of one to five lines. It moves with a tap, a
  key or the page turn.
- [ ] Automatic scrolling in scroll layout, with speed and pause within reach, for hands-free
  reading. It also works for vertical comics (B8.2).

**B3.12 — A page turn for EPUBs (P2, M)** · was R4.1, TAB-4 · after B5.5
Slide and None work for comics and Android PDFs. EPUBs always turn at once in the app.
- [ ] EPUBs can slide. A soft fade is offered everywhere, and Reduce Motion never shows movement.

---

## Epic 4 — Finding your way in a book

**B4.1 — The app's reading tools on the web and desktop (P0, M)** · was SRV-14, R4.3, R4.4, A1.5, PAR-4
The shared reader still jumps away for a footnote, with no way back.
- [ ] Footnotes and endnotes open over the page, with **Go to note**.
- [ ] After any jump, a Back pill returns to where you were, across several jumps.
- [ ] Printed page numbers show for EPUBs and PDFs that have them, and Go to page uses them.
- [ ] A click on a picture opens it full screen with zoom.
- [ ] The rules run from test cases shared with the app, as spreads and look-up already do.

**B4.2 — Bookmarks and page notes everywhere (P0, M)** · was V1.6, R4.5, PAR-4, A1.5
The server and app sync them. The web shows none, and the desktop keeps its own on one computer.
- [ ] The web reader and the desktop add, name, list and remove bookmarks and page notes in every
  format, through the server's existing endpoint.
- [ ] A marked page shows a corner sign on every client.
- [ ] The desktop sends its existing bookmarks the first time it syncs. Those on books that are
  only on this computer stay here.

**B4.3 — Printed page numbers in the app's EPUBs (P1, S)** · was PR-5
- [ ] Go to page is in Contents as well as the footer.
- [ ] The footer shows the printed page for EPUBs with a page list, as it does for PDFs.

**B4.4 — Contents that shows where you are (P1, S)** · was R4.6
The shared web contents already nests sections and marks the current one.
- [ ] In the app, sections nest under their chapter and each shows its page number.
- [ ] Each chapter shows its length or time to read on every client.

**B4.5 — Choose what the footer says (P2, S)** · was R4.2, PR-17
- [ ] A tap switches between page, minutes left in the chapter, time left in the book, percentage
  and nothing. The choice is remembered.

**B4.6 — Dictionary and translation (P1, M)** · was R4.7, F6.2, PAR-5, desktop DICT-1 · partly new
Today iOS uses its own Look Up, and other devices open Wiktionary.
- [ ] macOS opens its Dictionary app.
- [ ] Dictionary files you install (StarDict) work offline on Android, the web and the desktop, in
  a small panel over the page.
- [ ] *New:* **Translate** a selection through the system's translator. Where there is none, it
  opens a service you choose, after asking once before any text leaves the device.
- [ ] On Android, the selection clears when search opens over it. Look up is checked on iOS.

**B4.7 — Words you looked up (P2, M)** · New
- [ ] Looked-up words are kept with their sentence and book, if you turn it on.
- [ ] A list reviews them as flash cards and exports to CSV for Anki.

---

## Epic 5 — Turning pages, keys and windows

**B5.1 — Keyboards and page turners (P0, M)** · was TAB-2
The app has no keyboard support. Page turners send arrow or Page Up and Page Down keys.
- [ ] Arrows, Space, Page Up and Page Down turn pages in every format, the right way for
  right-to-left books. Home and End go to the ends of the chapter.
- [ ] Shortcuts open search, Contents and bookmarks and change the theme; Esc closes a panel. The
  system's shortcut list shows them.
- [ ] Nothing fires while you type. Checked with a keyboard case and one cheap Bluetooth remote.

**B5.2 — Volume buttons turn pages on Android (P1, S)** · was PR-16, TAB-3, R4.1
- [ ] Off by default, and only while a book is open.

**B5.3 — Choose your tap zones (P2, M)** · was TAB-1 · after B5.5
- [ ] **Sides** as now, **Either side turns forward** for one hand, or **Off**.

**B5.4 — Trackpad and mouse in the app (P2, M)** · was TAB-19
- [ ] The pointer hides while still, a scroll turns pages, covers respond to hover, and a
  secondary click opens a book's menu.

**B5.5 — Decide on a fork of flutter_readium (P0, S)** · New: a spike gathering limits found separately
These all wait on changes inside the plugin: tap zones and slides for EPUBs (B5.3, B3.12), dark PDF
pages and fit-page on Android (B6.2, B6.3), right-to-left pairs on Android (B3.4), and clearing a
selection (B4.6).
- [ ] List each change, its size on each system, and whether the plugin's maintainers would take
  it. Decide between sending them upstream, keeping a small fork, or living without.
- [ ] If it's a fork, pin it and write down how to follow new releases.

**B5.6 — Split View, Stage Manager and split screen (P1, M)** · was TAB-11, F8.4
- [ ] The app works at any window size, keeps its place through resizing (B2.3), and moves between
  one and two pages by the usual rule. Checked beside Notes on an iPad and in Android split screen.

**B5.7 — Two books at once (P2, M)** · was TAB-12
- [ ] Spike first: can Flutter open a second window on iPadOS and Android? If so, each window keeps
  its own book and place.

---

## Epic 6 — PDFs

**B6.1 — The Android landscape bug (P0, S)** · was PR-9
- [ ] Reproduce the PDF that drew below its frame on 9 December. Fix it or report it to the plugin,
  with a test file in the sample library.

**B6.2 — Fit and zoom for PDFs in the app (P1, M)** · was PR-10, TAB-13, F1.1 · after B5.5
- [ ] Choose fit page or fit width on both systems. Android always fits the width today.
- [ ] Pinch, double-tap and panning work on real tablets. A two-column page is readable in
  portrait.

**B6.3 — Dark PDF pages (P1, M)** · was PR-11 · after B5.5
- [ ] With a dark theme, PDF pages can go dark while figures keep recognisable colours, in the app,
  on the web and on the desktop. Where a view can't do it, the page dims instead.

**B6.4 — Crop the margins (P1, M)** · New
Wide margins make scanned books and papers small on an 8-inch screen.
- [ ] Cropping finds the text area by itself, can be adjusted by hand, and treats left and right
  pages separately. It's remembered per book and never changes the file.

**B6.5 — Highlights in PDFs on the web and desktop (P1, M)** · was SRV-15, desktop ANN-1
The desktop saves quotes from PDFs on one computer. The web draws the text layer but can't mark it.
- [ ] Select text to highlight it or add a note. It syncs with the page and the text's position.
- [ ] The app lists these highlights and opens their page, even before it can draw them.

**B6.6 — Highlights in PDFs in the app (P2, L)** · was PR-14, F1.1 · after B6.5
Readium's Android PDF library has no text selection, so this needs another PDF view or text from
the server.
- [ ] Spike iOS and one other Android view, with the cost of each.
- [ ] Then select, highlight and add notes as in an EPUB.

**B6.7 — A text view of a PDF (P2, M)** · New
The desktop has a Page text panel.
- [ ] The app and web can show a text PDF as flowing text in your reading font, page by page, and
  say plainly when a scan has none.

**B6.8 — Text from scans (P2, L)** · was desktop OCR-1
- [ ] Optional text recognition on your own machine makes scans searchable. It can be cancelled,
  its text deleted, and the file is never changed.

---

## Epic 7 — Highlights, notes and study

**B7.1 — Notes from every book, everywhere (P1, S)** · was F6.4, F5.5, SRV-17, SA-4
The app has this page and exports every book's notes as Markdown in a zip.
- [ ] The same page on the web and desktop: search, filters by book and colour, and Export all.
- [ ] The app's page also filters by colour.

**B7.2 — Longer notes (P2, S)** · was SRV-17
- [ ] Notes keep line breaks, bold, italics, lists and links, shown the same on every client.

**B7.3 — Highlights your way (P2, M)** · New
- [ ] Name the colours ("Definition", "Disagree") and add an underline style.
- [ ] Tag notes, and filter by tag across books.

**B7.4 — Notes in and out (P2, M)** · was F5.5, SA-5
- [ ] Export to a Readwise CSV, or into an Obsidian folder kept up to date.
- [ ] Import highlights from Kindle's `My Clippings.txt` and from KOReader, matched to your books,
  with a preview before anything is saved.

**B7.5 — Highlight with a pencil (P1, L)** · was TAB-17
- [ ] Spike first: does the plugin tell a pencil from a finger?
- [ ] Dragging a pencil across text highlights it at once. Tapping a highlight opens its note.

**B7.6 — Desktop quotes and notes sync (P1, M)** · New
Desktop quotes, and notes on PDF and comic pages, stay on one computer. Only EPUB notes made
elsewhere sync.
- [ ] Quotes and notes on books that also exist on the server sync like the app's highlights. Those
  on local-only books stay local, and each list says which is which.

**B7.7 — Look back over your highlights (P2, S)** · New
- [ ] A daily handful of past highlights, off by default, opens each one in its book.
- [ ] Share a quote as text or as a picture with the title and author.

**B7.8 — Handwriting (P2, S)** · was TAB-18
- [ ] Writing with a pencil or stylus works in every text field.

**B7.9 — Notes on comic pages (P2, S)** · was desktop ANN-1
The desktop has these.
- [ ] A comic page takes a note in the app and on the web too, listed and exported with the others.

**B7.10 — The notes screens, designed (P2, S)** · was S5.3.1, S5.7.1
- [ ] Add frames for the notes list and the phone layouts to the design, and match them.

---

## Epic 8 — Reading comics and manga

**B8.1 — Fit and zoom in the app (P0, M)** · was R5.1, TAB-13, SRV-16
The web and desktop have whole page, fit width, fit height and original size, remembered per comic.
The app fits the screen, with pinch and double-tap.
- [ ] The app has the same fits. **Fit width** scrolls down a page, then turns.
- [ ] While zoomed, a swipe pans and only a swipe at the edge turns. The next page starts at the
  top corner where reading begins. Zoom covers both pages of a spread.
- [ ] Fit, layout and direction are remembered per series once series exist (B10.1).

**B8.2 — Webtoons (P1, M)** · was R5.6, SA-6, TAB-15, MINI-18
- [ ] A comic whose pages are mostly more than three times taller than wide opens in vertical
  scroll, with no gaps, on every client.
- [ ] The strip can take 60%, 75% or all of the width. In landscape on a tablet it starts at 75%.
- [ ] On an iPad mini in portrait, check whether the screen's scroll tilt should change the default.

**B8.3 — Every page at a glance in the app (P1, M)** · was TAB-14, SRV-16
- [ ] A thumbnail grid for comics and PDFs marks the current page and bookmarks, and loads as it
  scrolls. Fixed-layout EPUBs join if Readium can draw their pages.

**B8.4 — No waiting on a page turn (P0, M)** · was V1.3, SRV-16
The server reopens the archive for each page. The web doesn't fetch AVIF pages ahead.
- [ ] The server keeps recent archives open. Page times for a 500 MB comic are measured before and
  after.
- [ ] The next three pages are ready on every client, AVIF included.
- [ ] Paging through 300 pages keeps the browser's memory flat.

**B8.5 — The right direction without asking (P1, S)** · was R5.3
Direction comes from ComicInfo, a Manga library, or your choice for that book.
- [ ] A choice on a series covers its other volumes. A Japanese book without other clues reads
  right to left.

**B8.6 — CB7, CBT and folders of images (P1, M)** · was V1.4, R5.4
- [ ] The server lists them, makes covers and streams their pages, so the web and app read them.
  Downloads arrive as CBZ, as CBR does now.
- [ ] Multi-part and password-protected archives say what's wrong.

**B8.7 — Backgrounds and borders (P1, S)** · was R5.5, SA-6
- [ ] The background can be black, white, paper, or matched to the page's edge.
- [ ] Trimming white or black borders is optional, per comic, and never changes the file.

**B8.8 — Fix a spread by hand (P1, S)** · New
Scans with a missing or extra page put every later pair out of step.
- [ ] **Shift by one page** re-pairs the spreads from here on, and is remembered.
- [ ] On a phone or in portrait, a wide page can be split into two in reading order, or turned
  sideways to fill the screen.
- [ ] The cases join [design/spreads.json](design/spreads.json), so every client agrees.

**B8.9 — Bookmark a panel (P1, S)** · was SRV-16
- [ ] A bookmark on a comic keeps a small picture of the page. One list shows them for this comic,
  another for all comics.

**B8.10 — Sharper, clearer pages (P2, M)** · New
The desktop can upscale local comics with Waifu2x.
- [ ] Brightness, contrast, sharpness and greyscale, per comic, for faded scans and e-ink.
- [ ] A magnifier follows your finger or pointer without leaving the page's fit.

**B8.11 — Panel by panel (P2, L)** · was R5.7, TAB-16
- [ ] Spike first: how well are panels found on western comics, manga and the sample library?
- [ ] Each tap moves to the next panel in reading order. A page without clear panels shows whole.

**B8.12 — Chapters inside a volume (P2, S)** · New
- [ ] Contents lists chapters marked in ComicInfo's pages or by folders inside the archive, so a
  collected volume can be read chapter by chapter.

**B8.13 — Who made it (P1, S)** · New
- [ ] A comic's page shows its writer, artists, publisher, characters, story arc and summary from
  ComicInfo, with links once people and tags have pages (B10.5).

**B8.14 — More picture formats (P2, S)** · New
- [ ] JPEG XL and HEIC pages show on every client, or the page names the format it can't show.

---

## Epic 9 — Comic collections and free comics

**B9.1 — The Marvel collection, served (P1, S)** · was C1.1, C1.6, C3.2, PAR-1
Multi-folder libraries, CBR, AVIF, dates and decades are built and were surveyed on the real
collection.
- [ ] Deploy to freya with the collection mounted read-only, and finish the first full scan.
- [ ] Record the scan time and the size of the database and covers in [deploy.md](deploy.md).
- [ ] The web's and desktop's decade counts match for the same files.

**B9.2 — Decades in the app (P1, M)** · was C3.3
- [ ] The decade row, year chips, In order and By series work as on the web. The app remembers the
  last decade per library.
- [ ] Scrolling stays smooth through the roughly 9,000 comics of the 1990s. Checked on an iPad.

**B9.3 — Decades in search (P2, S)** · was C3.5
- [ ] A chip narrows search results to one decade.

**B9.4 — Hidden copies on the desktop (P2, S)** · was C2.3
- [ ] Two copies of one issue in local folders show once, as on the server.

**B9.5 — Free comics to keep (P2, M)** · was MNG-2, MNG-3, MNG-4
- [ ] The Manga page gains shelves of public-domain and openly licensed comics, only from
  collections checked by hand, with each licence shown. They download into your library.
- [ ] Following one of these series marks new issues.

**B9.6 — The Manga page on the web and app (P2, M)** · was MNG-5
- [ ] The server serves the curated list. Downloads go into Uploads.

**B9.7 — Ask the publishers (P2, S)** · was MNG-1
- [ ] Ask VIZ and Shueisha whether a free reader may list or link to their free chapters. Until one
  says yes in writing, they stay links. Comikey's terms still need checking.

---

## Epic 10 — A library in order

**B10.1 — Series (P0, L)** · was F2.1, SRV-7, SRV-8, SA-2
Today a series is a name and a number on each book.
- [ ] **A record for each series:** its books, cover, description, direction and your progress.
- [ ] **Grouping rules with tests:** EPUB collections and Calibre series; ComicInfo, then names;
  volumes and chapters such as `v01`, `c012` and `Vol. 3 Ch. 14.5`. The library's kind picks the
  rules.
- [ ] **A series page on every client:** Continue, volumes and issues in order with specials apart,
  Mark all as read, and Download.
- [ ] **The grid can show series instead of books,** per library.
- [ ] One API serves the web, app, desktop and OPDS. The desktop answers it for local books too.

**B10.2 — What to read next (P0, S)** · was C3.4, PR-19, SRV-7, SRV-16, SA-2, F2.1 · after B10.1
- [ ] The end of a book or issue offers the next one in the order you opened it from: its series, a
  decade, or a reading list. It opens without going back to the library.
- [ ] In the app, it downloads the next one when on Wi-Fi.

**B10.3 — A home page worth opening (P1, S)** · was F3.2, SRV-12 · after B10.1
- [ ] Shelves for Continue reading, On deck, Recently added, Recently updated series, Want to read
  and pinned filters.
- [ ] You can reorder and hide shelves, and the order syncs.

**B10.4 — Edit a book's details (P1, M)** · was F2.2, SRV-9
The desktop can do this for local books.
- [ ] Admins edit the title, series, people, description, genres, tags, publisher, date, language,
  age rating and cover, for one book, a selection or a series.
- [ ] An edited field is locked against rescans until it's unlocked. Files are never changed.
- [ ] A comic's cover can be any of its pages.

**B10.5 — Browse and filter (P1, M)** · was F2.4, SRV-10
- [ ] Pages for each author, artist, genre, tag and publisher, linked from every book.
- [ ] Filters combine: library, kind, format, status, people, tag, year, language, length and
  rating.
- [ ] A filter can be saved, pinned to the home page, and synced.

**B10.6 — Reading lists (P1, M)** · was F2.5, SRV-11
- [ ] An ordered list mixes books and issues from any series. Keep it private, or have an admin
  share it.
- [ ] Import CBL files. Entries that don't match are listed so you can fix them.
- [ ] Continue opens the next unread entry. The app can download the whole list.

**B10.7 — Collections you can manage (P1, S)** · was S5.5.1, SRV-9 · not yet checked against the code
- [ ] Rename, delete and reorder collections on every client.
- [ ] Select several books on the shelf to add them to a collection, mark them or download them.

**B10.8 — Ratings and a reading diary (P1, S)** · New
- [ ] Rate a book and write a private review.
- [ ] Each reading keeps its start and finish dates, so a reread doesn't erase the first one.
- [ ] A **Stopped reading** status takes a book off Continue without calling it finished.

**B10.9 — Reading statistics and goals (P2, M)** · was F6.3, SRV-26, SA-3, S5.4.2
- [ ] Time and pages per day and year, books finished, streaks and favourite authors. Private to
  each reader, with CSV export.
- [ ] A yearly goal is optional and never nags. Admins see totals only.

**B10.10 — Details from online sources (P2, L)** · was F2.3, SRV-13, desktop META-1
- [ ] Open Library for books and AniList for manga need no account. ComicVine works with the
  admin's own key.
- [ ] Nothing is sent until a source is turned on, and its page says what it receives.
- [ ] Every match is reviewed before it's applied. Locked fields stay as they are.

**B10.11 — Duplicates and gaps (P2, S)** · was F2.6 · partly new
- [ ] Admin lists likely duplicates, and you choose which copy shows.
- [ ] *New:* a series page shows missing numbers, such as "You have 1–12 and 14".

**B10.12 — Remove a book in the browser (P1, S)** · New
Uploaded books can only be deleted on the server's disk.
- [ ] An admin can delete an uploaded book, after a question that names it, or replace its file and
  keep everyone's place and notes.
- [ ] Books in read-only folders can be hidden instead.

**B10.13 — Views that suit the library (P2, S)** · New
- [ ] Choose covers, covers with titles, or a compact list, per library. The choice is remembered.

**B10.14 — When something new arrives (P2, S)** · was F3.3
- [ ] A new volume in a series you read shows a badge. The admin can also send a webhook or an ntfy
  message.

---

## Epic 11 — Getting books in

**B11.1 — Uploads that resume (P0, M)** · was V1.5
An upload is one request, so a dropped connection starts over and Cloudflare's 100 MB limit stops
large comics.
- [ ] Uploads go in parts, show overall progress, and continue after a dropped connection or a page
  reload. A finished file is checked and published as it is now.

**B11.2 — Share to Cafe (P1, S)** · was F8.2, PR-20, TAB-20 · after B11.1
- [ ] On iOS and Android, sharing or dropping an EPUB, PDF or comic uploads it and can download it
  at once. *(Admins only, until roles exist: B14.2.)*
- [ ] A selected quote can be dragged into another app with its title and author.

**B11.3 — Open a file in the app without a server (P1, L)** · New
The app needs a server before it can show a book. The desktop doesn't.
- [ ] **Open with Cafe** works for EPUB, PDF, CBZ and CBR from Files, email and browsers. First run
  offers **Open a book** beside connecting to a server.
- [ ] These books keep their place, highlights and notes on the device, in their own shelf.
- [ ] Signing in later offers to upload them and carries their notes over.

**B11.4 — MOBI, AZW3 and FB2 (P2, M)** · was F1.3, desktop CNV-2
- [ ] With Calibre's `ebook-convert` installed, the server and the desktop turn them into EPUB and
  keep the original. Without it, they explain the option. DRM-protected files are refused
  clearly.

**B11.5 — Plain text, Markdown and web pages (P2, M)** · was desktop FMT-1
- [ ] `.txt`, `.md` and `.html` files open as books with chapters, a place and the usual type
  settings.

**B11.6 — Move from Calibre (P2, M)** · was F5.4, desktop MIG-1
- [ ] A Calibre library's series, tags, ratings and covers come across on the first scan, on the
  server and the desktop.

**B11.7 — Move from Kavita (P1, L)** · was SRV-28
- [ ] Import readers, progress, Want to Read, collections, lists, ratings and notes, matched by
  file path, from Kavita's API or a copy of its database.
- [ ] A dry run shows what matches before anything is written. Running it twice changes nothing
  more. Readers get invite links, because passwords can't move.

**B11.8 — Your reading history (P2, S)** · New · after B10.8
- [ ] Import and export finished books, ratings and dates as a Goodreads-style CSV.

---

## Epic 12 — Offline and on other devices

**B12.1 — Install the web app and read offline (P1, L)** · was F8.1, SRV-20
- [ ] Cafe installs from Chrome, Edge and Safari with its own icon.
- [ ] **Keep for offline** stores a book in the browser. Your place and notes go to the server when
  you're back, by the app's rules.
- [ ] A list shows offline books and their sizes, with Remove.

**B12.2 — KOReader (P1, M)** · was F5.2, OPDS-11, SRV-27, SA-5
- [ ] E-readers running KOReader save their place to Cafe, and Cafe opens nearby. Books are matched
  by the file's hash.
- [ ] The desktop can use any KOReader sync server for local books.
- [ ] Start with a manual "use this place", because automatic sync can undo progress.

**B12.3 — Kindle and Kobo (P2, M)** · was F5.3, SRV-27
- [ ] Send a book to a Kindle by email through the admin's own mail server.
- [ ] Decide on Kobo after seeing how Kavita's sync works in practice.

**B12.4 — Books that download themselves (P1, S)** · New
The app can download the next three in a series when asked.
- [ ] **Keep the next few ready** downloads unread volumes of a series, list or shelf on Wi-Fi as
  you finish others, within the storage limit.

**B12.5 — More than one server (P2, M)** · was F8.3
- [ ] The app and desktop sign in to several servers. Each keeps its own downloads and unsent
  changes.

**B12.6 — Your devices, in the app (P2, S)** · was PAR-2, PR-3
- [ ] The app lists signed-in devices and can sign one out. The web can rename them.

**B12.7 — E-ink and home screens (P2, M)** · was F8.4
- [ ] An e-ink mode has no animation, pure black on white, and a full refresh every few turns.
- [ ] A Continue reading widget on iOS and Android.

**B12.8 — Reading trackers (P2, M)** · New
- [ ] Finished volumes can be sent to AniList or another tracker, per reader, off by default. It
  says what it sends.

---

## Epic 13 — Catalogs and other servers

**B13.1 — Addresses that are secrets (P0, S)** · was OPDS-4
Kavita puts each reader's key in the address, and the desktop saves addresses in a plain file.
- [ ] The desktop keeps the address in the keychain, and only the host in its files, lists, logs
  and backups.
- [ ] A new key keeps the catalog, its name and its downloads.

**B13.2 — Cafe's catalog in real reading apps (P1, M)** · was OPDS-10
- [ ] Sign in, browse, search, download and stream from KOReader, Panels, Chunky, Moon+ Reader,
  Librera and Thorium. Results go in the README.
- [ ] Both feed versions pass an OPDS validator.
- [ ] The desktop suggests the catalog of the server it's signed in to.

**B13.3 — Catalogs in the app (P1, L)** · was OPDS-5
- [ ] Decide first whether the app reads feeds itself or the server does it (B13.9).
- [ ] Add, browse, search and download from a catalog as on the desktop, with passwords in the
  system's secure storage.

**B13.4 — Read a catalog's comic without downloading it (P1, L)** · was OPDS-6, SA-1
- [ ] A streamed comic opens at once on the desktop, then in the app, with spreads, direction and
  zoom. **Download to keep** carries your place over.

**B13.5 — Checked with Kavita, Komga and Calibre (P1, M)** · was KAV-3, OPDS-1, OPDS-2 · after B13.1
- [ ] Browse, search, download and read from each on the desktop. Their feeds become test files with
  the keys replaced. The README has a short table of what works.
- [ ] Kavita's progress marks show as progress, not as signs in titles.

**B13.6 — More ways to sign in to a catalog (P1, S)** · was OPDS-3
- [ ] Digest (Calibre's default), bearer tokens and OPDS Authentication 1.0. A refused sign-in asks
  again without losing your place.

**B13.7 — Kavita beside Cafe (P2, M)** · was KAV-1, KAV-2, KAV-4
Lowered from P0: Cafe now aims to make Kavita unnecessary. It's still needed for B14.8's comparison
and for B13.5.
- [ ] An optional Compose profile runs a pinned Kavita on the same folders, read-only, with its
  settings backed up. The deploy guide covers https, updates and keys.
- [ ] A report lists files the two servers would group differently. It renames nothing.

**B13.8 — Your place in Kavita (P2, L)** · was OPDS-8 · after B13.5
- [ ] Send or take your place by hand first. Automatic sync waits until a month of real use shows it
  right.

**B13.9 — Outside catalogs through the server (P2, M)** · was OPDS-9
- [ ] An admin adds a catalog once. Readers browse it on the web and in the app and never see its
  key.

**B13.10 — Richer feeds (P2, M)** · was OPDS-7, OPDS-12, OPDS-11
- [ ] **Reading other catalogs:** filters, grouped shelves and pinned shelves.
- [ ] **Cafe's own feed:** Want to read, Finished and reading lists, small covers in lists, optional
  progress marks, and a proper sign-in document.

---

## Epic 14 — Running the server

**B14.1 — Run it without a terminal (P1, M)** · was V1.9, SRV-6, F7.3, F7.2, S6.5.1
Admin shows the version, disks, backups, warnings and unreadable files.
- [ ] A Tasks page shows each scan, backup, cover rebuild, index rebuild and cache clean-up: last
  run, how long it took, next run, and Start. Each library has its own scan interval.
- [ ] `/readyz` fails when the database or disk can't be used.
- [ ] The last 1,000 log lines can be read and downloaded with secrets removed. Unreadable files
  have Try again.
- [ ] Library, reader and device totals show in Admin. `/metrics` is optional.

**B14.2 — Invites, roles and age ratings (P1, M)** · was V1.8, SRV-24, F4.3, PAR-2
- [ ] An invite link expires, sets the libraries, and works in the web, app and desktop.
- [ ] Permissions to download, upload and edit details are separate from Admin.
- [ ] A reader can be limited to an age rating. The admin chooses what happens to unrated books.

**B14.3 — Two-factor and single sign-on (P1, M)** · was F4.1, F4.2, SRV-25, PAR-2
- [ ] Password accounts can add a code from an authenticator app, with recovery codes.
- [ ] OpenID Connect works with Authentik, Authelia, Keycloak and Pocket ID, in the web, app and
  desktop through the system browser.

**B14.4 — Security review (P0, S)** · was F7.4
Raised from P1, because the server is already on the internet and the image is about to be public.
Responses set no content security policy today.
- [ ] Add a content security policy that still lets EPUBs draw, and block scripts in books.
- [ ] Check cookies, upload limits (zip bombs, paths that escape), image sizes, rate limits beyond
  sign-in, and the code under `register`. Fix what's found, with a test for each.

**B14.5 — Tokens for scripts (P2, S)** · was F4.4
- [ ] Named, revocable API tokens, read-only or read-write.

**B14.6 — Small machines and NAS boxes (P1, M)** · was SRV-4
- [ ] Memory and first-page time on a 2 GB Raspberry Pi 4 and a NAS with 10,000 comics, with a
  written budget and the needs stated in the README.
- [ ] Tested templates for Unraid, TrueNAS and Synology.

**B14.7 — Books in a bucket (P2, L)** · was F7.1, R10.1
- [ ] Follow [ADR 0006](docs/adr/0006-s3-storage.md). Parked unless the VPS becomes the main server.

**B14.8 — Measured beside Kavita (P1, S)** · was SRV-29, SRV-30 · after B13.7
- [ ] Scan times, memory, library load, book open and page turns on the same folders, in
  `docs/kavita-comparison.md` and repeated each release.
- [ ] The README says who should pick which.

**B14.9 — Languages (P2, M)** · was F8.5, SRV-23
- [ ] Text moves into translation files for the web, app and desktop menus, with plurals and dates.
  Start with the languages people ask for.

**B14.10 — Private shelves (P2, S)** · New
- [ ] The app can ask for Face ID, a fingerprint or a PIN to open.
- [ ] A reader can hide books or a library from home, search and history until unlocked.

---

## Epic 15 — Accessible, and read aloud

**B15.1 — Screen readers in the app (P0, M)** · was R7.1, A1.7, S5.7.2
- [ ] With VoiceOver and TalkBack, find, open and read a book from page to page without help. Every
  control says its name and value. Record the walk-through.

**B15.2 — Large text and small phones (P0, M)** · was R7.2, A1.7, S5.7.1
- [ ] Every screen, the reader included, works on an iPhone SE-size phone and at 200% text with
  nothing cut off.

**B15.3 — The web for everyone (P1, M)** · was SRV-19
- [ ] Everything works by keyboard with visible focus. CI checks the library, reader and panels
  against WCAG 2.2 AA.
- [ ] VoiceOver on iPad Safari and NVDA on Firefox read a book and announce page turns.

**B15.4 — Screen readers on the desktop (P1, S)** · was desktop A11Y-1, SD3.3, THM, TXT
Orca passed on Linux.
- [ ] VoiceOver and Narrator pass on the installed app, including Settings, themes and type.
- [ ] Orca passes again for the theme and settings work added since.

**B15.5 — Read aloud (P1, L)** · was F6.1, PAR-6, desktop TTS-1
- [ ] Spike first: which voices does each client have, WebKitGTK included?
- [ ] The sentence being read is highlighted and pages turn, for EPUBs and text PDFs. Speed, voice
  and a sleep timer work the same on every client.
- [ ] The app keeps reading with the screen locked, with lock-screen and headphone controls.
- [ ] System voices only, so no text leaves the device.

**B15.6 — Books with sound (P2, L)** · New
- [ ] Audio and video inside an EPUB play in place on every client.
- [ ] EPUBs with recorded narration highlight the text as it plays.

---

## Epic 16 — Fast and light

Targets are for release builds. The iPad mini 6 is the reference tablet: 4 GB of memory, 60 Hz.

**B16.1 — Numbers from real devices (P0, S)** · was MINI-1, MINI-2, TAB-23, R8.1
- [ ] Steps to profile on the mini are in [deploy.md](deploy.md).
- [ ] `docs/perf-mini.md` records cold start, library scrolling, opening a book, page turns, setting
  changes, memory after 30 minutes and battery after an hour. It uses the same named books each
  time, including a long novel, a 500-page scan and a 300-page comic.
- [ ] The same for one mid-range Android phone.

**B16.2 — Frame times from the app itself (P1, S)** · was MINI-3
- [ ] A hidden switch logs frame times and heat per screen to a file you can share.

**B16.3 — The library shows at once (P0, S)** · was MINI-4
It waits for sync today.
- [ ] The saved shelf shows within 300 ms of closing a book, and updates in place without jumping.

**B16.4 — Covers at the size shown (P0, S)** · was MINI-5
Covers are decoded at full size in the grid.
- [ ] Covers decode at their size on screen. Scrolling 200 books keeps 95% of frames under 16.7 ms.

**B16.5 — Smooth page turns (P0, M)** · was MINI-7, R8.1, TAB-23, A1.1
- [ ] 95% of frames under 16.7 ms (8.3 ms at 120 Hz) for EPUB, PDF and comics, one and two pages,
  on an iPad and an Android phone. Saving and sending your place never runs during a turn.

**B16.6 — Comics within memory (P0, M)** · was MINI-11, MINI-12, R8.3, TAB-23
- [ ] Decode the current spread, two pages ahead and one behind, at the width the screen needs.
- [ ] A written memory budget per format. A memory warning frees what can be rebuilt, and an app
  closed by the system reopens on the same page.
- [ ] A 600-page volume keeps memory flat with no blank pages.

**B16.7 — Quick to open (P1, M)** · was MINI-6, MINI-9, MINI-10, R6.1
- [ ] A cold start takes under 1.5 seconds. A long downloaded novel opens in under 1 second, and a
  streamed comic's first page shows in under 1.5 seconds at home.
- [ ] Fast scrolling in a 500-page scan shows a page within 250 ms of stopping.

**B16.8 — Settings feel instant (P1, S)** · was MINI-8, R8.2
- [ ] Size, theme and margin changes show within 150 ms, even in a long novel. Slower ones show
  quiet progress.

**B16.9 — Quiet while you read (P1, M)** · was MINI-13, MINI-14, MINI-15, R8.3
Sync asks the server every 30 seconds.
- [ ] Nothing redraws on a still page. Sync checks less often while reading and sends your place
  after a pause in turning.
- [ ] An hour of reading uses no more battery than Apple Books, without heat. Low Power Mode does
  less still.

**B16.10 — Work behind the page (P1, S)** · was MINI-16, MINI-17
- [ ] Page turns stay smooth while a 300 MB comic downloads.
- [ ] With 5,000 notes, a sync change takes under 50 ms and the Notes page opens in under 300 ms.

**B16.11 — Big libraries (P0, M)** · was SRV-5, C1.6, desktop LIB-6
- [ ] **50,000 files on a Raspberry Pi 4:** listed within 30 minutes and rescanned within a minute,
  with covers and search filled in behind.
- [ ] **20,000 books:** the library shows in under a second and scrolls smoothly on the web and app.
- [ ] The desktop moves to SQLite if 5,000 books or page turns miss their limits.

**B16.12 — A quick web app (P1, M)** · was SRV-22
- [ ] The library loads under 250 KB of script, checked in CI. Readers load when a book opens.
- [ ] The grid draws only the rows on screen.
- [ ] From a Pi over Wi-Fi, the first page shows in 2 seconds and a book opens in 1.

---

## Epic 17 — The desktop as a home library

**B17.1 — How it starts and what it shows (P1, S)** · was desktop GEN-1
Settings explains startup but doesn't let you choose it.
- [ ] Start with the last book, the library or the Gutenberg page. Set the default sort and cover
  size. A missing book falls back to the library.

**B17.2 — Input and motion (P1, S)** · was desktop GEN-2
- [ ] Choose what the wheel and arrow keys do in paged reading. Reduce motion follows the system or
  stays on.

**B17.3 — Storage in plain view (P1, S)** · was desktop GEN-3
- [ ] Settings shows where books, notes and caches live, their sizes and limits, and what backups
  and sync include. Clearing a cache says first what goes.

**B17.4 — Settings that hold on every system (P1, S)** · was desktop SET-1, SET-2, SET-3, RDR-3
Built and checked on Linux, apart from what's below.
- [ ] Two windows changing different settings keep both changes, and a failed save is shown. Confirm
  with tests that upgrades and resets behave by scope.
- [ ] On macOS, Windows and Flatpak, check Settings, themes, look-up and saving notes.

**B17.5 — Search inside every local book (P2, L)** · was desktop FTS-1
- [ ] An index built in the background, kept on this computer, and easy to delete.

**B17.6 — Convert and repackage (P2, L)** · was desktop CNV-1, CNV-3
- [ ] Save a CBR, CB7, CBT or image folder as CBZ.
- [ ] Convert several DRM-free books with presets, progress and a check of each result.

**B17.7 — Change the files themselves, if you ask (P2, L)** · was desktop EDT-1, EDT-2
- [ ] Write edited details into an EPUB or CBZ, with a backup, keeping your place and notes.
- [ ] Prototype an EPUB editor with preview, validation and undo before committing to one.

**B17.8 — Copy to a device (P2, M)** · was desktop DEV-1, DEV-2
- [ ] Copy books to a folder or drive with a naming pattern. Look at MTP afterwards.

**B17.9 — Scripts and extensions (P2, M)** · was desktop CLI-1, EXT-1
- [ ] `--add`, `--list`, `--export-notes` and `--backup` work without a window. Extensions wait until
  those have settled.

**B17.10 — Share and list your library (P2, L)** · was desktop CAT-1, SRV-5
- [ ] Open a saved filter as its own library and export the list as CSV.
- [ ] Document sharing a local library through the optional server.

**B17.11 — News as a book (P2, L)** · was desktop NEWS-1
- [ ] A feed you subscribe to becomes an EPUB on a schedule, keeping a few past issues.

---

## Decisions needed

| Decision | Holds up | Suggestion |
|---|---|---|
| ~~Pay for an Apple Developer account, or rebuild weekly?~~ | B1.3, B1.5 | **Decided 16 December 2026:** no paid account for now. Unsigned builds, as set out in [backlog-v1.md](backlog-v1.md#no-paid-signing). |
| Who comes first: comic and manga readers, or ebook readers? | Milestones 2 and 3 | Finish milestone 2 for both, then series. |
| Do comic and manga libraries show series by default? | B10.1 | Yes for comics and manga, no for books. |
| Should a book's own font and styles be the default? | B3.1 | Test it in B2.7 before changing it. The current default is what readers know. |
| Fork flutter_readium? | B5.5 and what waits on it | Decide after the spike. |
| Which machine is the main server: the Pi, freya or the VPS? | B9.1, B14.7, B1.10 | Wherever the books already are. |
| Which metadata sources may the server call? | B10.10 | Only those an admin turns on. |
| Does the app read OPDS feeds itself, or through the server? | B13.3, B13.9 | Through the server, so keys stay off phones. |
| Should tap zones and fit sync between devices? | B5.3, B8.1 | Keep them per device. |
| How quickly must another device see your place? | B16.9 | Within a minute of putting the first one down. |
| How big is the largest library to support? | B16.11 | 50,000 files, until someone has more. |
| Should settings also accept `CAFE_*` names? | B1.2 | Yes, before the first public tag. |
| Include `Marvel_Backup` and the Omnibus? Order within a decade? Date of a reprint? | B9.1 | Leave both folders out until they're compared. Open in order. Use the file's date. |
| Is a hand-kept list of free manga worth it? Western comics too? | B9.5, B9.6 | Keep the list small, and include public-domain Western comics. |

## Not planned

- **Removing DRM,** a bookshop, or social features.
- **Audiobooks** (was F1.4). Audiobookshelf does this well, and B15.6 covers books that contain
  audio.
- **Filling in PDF forms** or running scripts in PDFs.
- **Scraping publishers' sites** or using their undocumented APIs. MangaDex stays out because most
  of it is fan translation.
- **An AppImage,** which would have to bundle a browser engine.
- **Paid extras.**

---

## Where the old stories went

Stories not listed in a "was" line above are finished. Their evidence is in the archived file.

| Archived backlog | Already finished | Still open, now in |
|---|---|---|
| [backlog.md](docs/legacy/backlog.md) (R) | R1.1, R1.2, R2.1, R2.6, R2.7, R3.1, R5.2 | Epics 2–5, 8, 15, 16 |
| [backlogv2.md](docs/legacy/backlogv2.md) (V, A, F) | V1.2, V1.7, A1.3, F3.1, F5.1; F8.6 pointed to the desktop plan | All epics |
| [backlog-comics.md](docs/legacy/backlog-comics.md) (C) | C1.2, C1.3, C1.4, C2.2, C3.1 | Epics 2, 9, 10 |
| [backlog-kavita.md](docs/legacy/backlog-kavita.md) (KAV, OPDS) | None | Epics 12, 13 |
| [backlog-mini.md](docs/legacy/backlog-mini.md) (MINI) | None | Epics 8, 16 |
| [backlog-practical.md](docs/legacy/backlog-practical.md) (PR) | PR-4, PR-6, PR-7, PR-8, PR-12 | Epics 1–7, 10–12 |
| [backlog-tablet.md](docs/legacy/backlog-tablet.md) (TAB) | TAB-5, TAB-6, TAB-7, TAB-8, TAB-9, TAB-10, apart from checks on real tablets (B2.1) | Epics 2, 3, 5–8, 11, 16 |
| [backlog-server.md](docs/legacy/backlog-server.md) (SRV) | SRV-2 (not committed) | Epics 1–4, 6–8, 10–12, 14–16 |
| [backlog-desktop.md](docs/legacy/backlog-desktop.md) (PAR, SA, MNG) | PAR-3 | Epics 2, 4, 7–10, 12–15 |
| [desktop/backlog.md](docs/legacy/desktop/backlog.md) (S) | S1–S4, S6, S7, some through the production backlog | Epic 1 |
| [desktop/backlog-prod.md](docs/legacy/desktop/backlog-prod.md) | FIX-1, SEC-1, SEC-2, DATA-1, DATA-2, CRASH-1, OPEN-1, OPEN-2, LIB-1 to LIB-5, EPUB-1, CMX-1 to CMX-6, SRV-1 to SRV-3, PDF-1 to PDF-5, VER-1, RDR-1, RDR-2, BKP-1. TYPO-1 was finished by TXT-2 and TXT-7. | Epics 1, 2, 4, 6, 7, 10, 11, 15–17 |
| [desktop/backlog-desktop.md](docs/legacy/desktop/backlog-desktop.md) | THM-1, THM-2, TXT-1, TXT-3 to TXT-6 on Linux | Epics 2, 3, 15, 17 |

[plan.md](plan.md) and [desktop/plan.md](desktop/plan.md) keep the original milestones and design.
Many of their boxes were never ticked. Their unfinished stories are here (the `S` and `SD` ids),
so plan new work from this file.
