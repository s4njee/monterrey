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

## First: what was lost with the home server

The home server was wiped by accident on 25 December 2026. Cafe ran there, and its backups were on
the same machine. Most of it survives: a full copy of Cafe's folder was made on the Mac on
23 December, with the code, git history, settings files, covers and database. This list comes from
that copy, the project's records and the code. Nobody has looked at the server, its disks or the
iPads since.

**Lost from the server**
- [ ] **Reading after 23 December, 14:36 (US Central),** the time of the newest database backup in the
  copy. On the afternoon of 24 December the server had at least one more book with a reading place,
  three more synced items and one more reading session than that backup. The iPads may hold some of it.

**Probably lost**
- [ ] **The three books in the "Home ebooks" library.** They were in the home folder, not on the RAID.
  Nobody has searched for other copies yet.
- [ ] **Any later edits to files in the project folder.** The copy matches commit `8f39d1b`, which is in
  `main`. On 24 December the server listed the same changed files, but only their names were compared.
- The two folders of extra database backups on the server, from 23 and 24 December.
- The Docker images. They can be built again from `main`.

**Not lost**
- **The database up to that backup:** accounts, places, highlights, notes, lists and reading time.
- **The settings files,** as they were on 23 December. They hold passwords, so keep the copy private.
- **The setup:** port 8080, host networking, the libraries (Library, Home ebooks and Books), the hidden
  Marvel library, and the rules that leave out Akira and most of the sheet music. It's all in the
  backup. The update of 24 December changed only the version.
- **The uncommitted work in the project folder:** Epics 9 and 10, part of 11, the PDF year fix and
  B1.11. All of it was merged in [pull request 1](https://github.com/s4njee/monterrey/pull/1) on
  22 December.
- **The server's code:** it ran `main` at `bbc9e73`, which is on GitHub.
- **The other books and comics.** They're on a separate RAID pool, which the owner says the wipe didn't
  touch. Nobody has opened them since; the steps below include that check.

**Not checked**
- [ ] **The covers in the copy** (4.1 GB): whether they're complete. Cafe makes them again from the books.
- [ ] **The two iPads.** The app keeps its own copy of downloaded books, reading places, highlights and
  notes, up to its last sync. iPad backups leave that copy out.

**Until the server is restored, keep the iPads' copy safe**
- **Don't delete the app.** That erases its copy. Installing a new version over the old one, with the
  same bundle ID, keeps it. The installed version stops opening on 30 December, which erases nothing.
- **Don't sign in to a new, empty server from the iPads.** If it has the old address and gives the
  account the same number, which is likely for the first account, the app takes it for the old server
  restored from a backup. It then replaces the synced highlights, notes and places with what the new
  server has. It doesn't send the old ones back, because a new server gives every book a new ID.
- Signing out keeps places and notes. Downloaded books go only if you choose to remove them.

**Getting it back, in this order**
- [ ] Write nothing to the wiped disk until it's decided whether to try recovering files from it.
- [ ] Make a second copy of the Mac's copy, on another disk.
- [ ] Try the backup on a temporary server first: `monterrey-20261223-203556.db`, from 23 December,
  14:36. [Restore](deploy.md#backups) a copy of it and start `main` on that. SQLite's quick check
  passes. The backup has schema 23 and `main` uses 33. Another copy with schema 23 updated
  without trouble on 24 December, but this file hasn't been tried. Don't sign in to the trial from the iPads.
- [ ] Check that the RAID mounts and its books open, and mount them at the same paths as before.
- [ ] Copy the app's data from both iPads to the Mac, in case the next step goes wrong. Xcode can
  download an app's container from a connected device; this hasn't been tried with Cafe.
- [ ] Restore the backup on the rebuilt server, **at the same address and port**, and only then sign in
  from the iPads. Accounts and books keep their IDs, so the iPads send back the newer places,
  highlights and notes they have (B1.11). At another address the app starts a separate, empty copy,
  and sends nothing. Reading time isn't sent back.
- [ ] Set `MONTERREY_BACKUP_COMMAND` (B1.10), so backups also go to another machine.

---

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
| CB7, CBT, folders of images | ✅ | ✅ | ✅ | |
| TXT, Markdown, web pages | ✅ through a server | ✅ | ✅ | |
| MOBI, AZW3, FB2 | ◐ through a server with Calibre | ◐ needs Calibre, which the Docker image lacks | ✅ with Calibre | |
| Open a file without a server | ✅ real devices not checked | — | ✅ | |
| Themes, warmth, fonts, margins, spacing, presets | ✅ | ✅ | ✅ | B3.1 |
| Custom page colours, theme by time of day | ✅ | ✅ | — | Desktop not checked (B3.8) |
| Fonts an admin uploads for everyone | ◐ Android 11 and later; iOS not checked | ✅ | — | B3.9 |
| Letter, word and paragraph spacing, presets, own fonts | — | — | ✅ | B3.2, B3.9 |
| Two-page spreads | ✅ | ✅ | ✅ | B3.10 |
| Settings for one book | ✅ devices not checked | ✅ | ✅ on this computer | |
| Reading ruler, automatic scrolling | ◐ devices not checked | ✅ | ◐ not checked | B3.11 |
| Pages that slide or fade | ◐ EPUBs not checked on devices | ✅ | ◐ not checked | B3.12 |
| Highlights and notes in EPUBs | ✅ | ✅ | ✅ | |
| Highlights in PDFs | ◐ Android 15, or 12 and later with updates; iPad touch not checked | ✅ | ✅ | B6.6 |
| PDF page fit, dark pages, cropped margins | ✅ | ✅ | ◐ not checked | B6.2 |
| PDF as flowing text | ✅ | ✅ | ◐ not checked | |
| Text from scanned PDFs | ✅ | ✅ an admin starts it | — | |
| Bookmarks and page notes, synced | ✅ | ✅ | ✅ | |
| Footnotes in place, Back after a jump, image viewer | ✅ | ✅ | ✅ | |
| Printed page numbers | ✅ | ✅ | ✅ | |
| Installed dictionaries, translate, words you looked up | ✅ iOS menu not checked | ✅ | ◐ words stay on this computer | B4.6 |
| Search in EPUBs and PDFs | ✅ | ✅ | ✅ | |
| Notes from every book on one page | ✅ | ✅ | ✅ | |
| Comic fit choices, thumbnail grid | ✅ | ✅ | ✅ | |
| Webtoons, backgrounds, picture adjustments, magnifier | ✅ | ✅ | ✅ | |
| Panel by panel | ✅ | ✅ | ✅ | — |
| Next book in a series, decade or list | ✅ | ✅ | ✅ | |
| Browse by decade | ✅ not timed on an iPad | ✅ | ✅ | B9.2 |
| Free comics to keep, links to free manga | ✅ | ✅ | ◐ not seen in its window | B9.5, B9.7 |
| Series pages, home shelves, filters | ✅ | ✅ | ✅ | |
| Reading lists | ◐ no CBL import | ✅ | ✅ | |
| Ratings, diary, statistics | ✅ | ✅ | ✅ | |
| Reading history as a CSV | — | ✅ | ✅ | |
| Editing metadata | — | ✅ admins | ◐ local books, one at a time | |
| Read aloud | — | — | — | B15.5 |
| Offline reading | ✅ | ✅ over https; not seen in Safari | ✅ | B12.1 |
| Keyboard | ✅ | ✅ | ✅ | B5.1 |
| OPDS catalogs from other servers | ◐ through a server; real devices not checked | ✅ | ✅ | |

**The server** has accounts, per-library access, sync, full-text search, OPDS, nightly backups,
disk limits, uploads that resume, invites for readers moving from Kavita, libraries set up in the
browser and a published image workflow. It has no single sign-on, and no invites for other readers.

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
- [x] **iPad and iPhone:** choose between a paid Apple Developer account (TestFlight) and a weekly
  rebuild. Write the choice and its steps in [deploy.md](deploy.md).
  *24 December 2026:* a weekly rebuild, as decided on 16 December. The steps are under
  [iPad](deploy.md#the-7-day-limit).
- [ ] **Android:** CI builds an APK signed with a real key. Installing it over an older one keeps
  downloads and the sign-in.
  *24 December 2026:* the release build signs with a key as soon as its two secrets are set; until
  then it makes a throwaway one and signs the same way, so every build tries those steps. Still to
  do: make the key ([how](deploy.md#android)), then install one release over another on a device.
- [x] Moving from a debug-signed build to the new key is documented, since Android requires
  removing the old app first. *24 December 2026:* [deploy.md](deploy.md#android).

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
- [x] Find out why a warm EPUB launch didn't update its last-opened time.
  *24 December 2026:* the check caused it. The reader records an opening when it's ready to turn
  pages, a moment after text shows, and the Mac check opened the next file in that moment. Leaving
  a book as soon as text showed did the same in Chromium, and staying recorded it. On Linux a warm
  launch records it. The Mac check now waits for the time, but hasn't run on a Mac since.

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
  version working. *24 December 2026:* the check is done: once a day when it's turned on in
  Settings, or by a button, with a link to the release and what changed. It installs nothing, since
  that needs the signing keys. Seen in the window on Linux with a stand-in for GitHub.

**B1.8 — Safe server updates (P1, S)** · was SRV-3, S6.1.2
The server already refuses a database from a newer version.
- [x] Before a migration, the server backs up the database and logs where. A failed migration
  leaves the database as it was and says how to go back.
- [x] Admin shows when a newer release exists, with its notes. The daily check can be turned off.
- [x] Release notes put breaking changes first.

*Done 24 December 2026* on the server and in the browser. A server from before Epic 12 was updated on
a temporary library, refused by the older version, and taken back with the command its log gives
(`database_test.go` also has an update that fails half way, and one with no room for the copy). Admin
was seen in Chromium with a made-up newer release: the cloud thread couldn't reach GitHub's answer for
`cafe`, so the real one has only been read in tests, and there's no release to find yet. The notes
are in [docs/releases](docs/releases/README.md), and a version can't be tagged without them.

**B1.9 — "Please update" instead of odd failures (P1, S)** · was V1.10, PAR-2, S6.1.2
- [x] The app and the desktop send their version. The server answers `426` when a client is too
  old, and the client says to update.

*Done 24 December 2026* on the server, the app and the desktop. What waits to be sent is kept until
the update. Both also say which side to update when the API's version differs. The desktop was seen
in its window on Linux against a server that wants a later version; the app by its tests only.
Versions from before this don't say what they are, so the server can't refuse them.

**B1.10 — Backups off the machine (P1, S)** · was V1.1
Nightly backups stay on the same disk as the database.
- [x] `MONTERREY_BACKUP_COMMAND` runs after each backup, for example to copy it to a bucket or
  another computer. A failure shows in Admin.

*Done 24 December 2026.* It's tried again every hour until it works, and copies backups made from the
command line too. Tried with rclone in a container on the image's base, copying to another folder,
and in Chromium for a failure. Not tried with a real bucket. [How to set it up](deploy.md#backups).

**B1.11 — Devices notice a restored server (P1, S)** · New
After a restore, devices kept a sync position the server hadn't reached yet, and silently missed
changes until it had.
- [x] The app and the desktop read everything again after a restore, and send back what they have that
  is newer than the backup. Deletions aren't repeated, so a restore can undo one.
  *22 December 2026:* `restored_server_test.dart` (app), `restored_server.rs` (desktop),
  `TestSyncCursorAheadOfTheFeed` and `TestRestoreKeepsTheCurrentDatabase` (server). The app's sync
  code was also run against a real server through a backup and a restore. The desktop was tested
  against a stand-in server only. The browser keeps no sync position.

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
- [x] One checklist covers an iPad, an iPad mini, an iPhone, an Android tablet and phone, two
  browsers, and the desktop on each system it ships for. Results go in a dated table in
  `docs/release-checks.md`.
- [x] It includes the app and the desktop signed in to one server, as in
  [desktop/README.md](desktop/README.md#checking-parity-with-the-app), and the
  [typography checks](desktop/TYPOGRAPHY-QA.md) on macOS and Windows.
- [x] The server is [measured beside Kavita](docs/kavita-comparison.md#repeating-it) again (B14.8).

*Done 24 December 2026:* [docs/release-checks.md](docs/release-checks.md). Its first table is empty: no
release has been checked with it yet.

**B2.3 — The place never moves (P0, S)** · was TAB-21, R3.3
- [x] An automated test opens an EPUB mid-chapter, then rotates, resizes and opens the sidebar
  20 times. It ends in the paragraph where it started.
- [x] A PDF, a comic and a fixed-layout EPUB end on the same page, or the spread that holds it.
  *21 December 2026:* fixed on the way: in the app on Android, opening the settings sidebar could
  leave an EPUB stopped between two columns. Readium kept a page width from partway through the
  change; `page-width.js` now passes on every resize. On the tablet emulator (landscape) the width
  was stale after 13 of 24 openings and closings before, and after none of 24 since. Page turns, an
  uploaded font and rotation also lined up.

*Done 24 December 2026:* `web/e2e/place-holds.mjs` takes all four through 20 rounds of turning the
window, resizing it and opening the sidebar, in Chromium, and CI runs it. The desktop uses the same
reader. In the app a widget test does it with a comic (`reader_page_test.dart`); EPUBs and PDFs are
drawn by Readium's own views, which don't run in tests, so those are on the
[release checklist](docs/release-checks.md).

**B2.4 — The same sentence on another device (P1, S)** · was R6.2, A1.1, desktop SRV-4, SD0.2, SD2.3
- [ ] A position saved on a real iPad opens at the same sentence on the desktop, the web and
  Android, and back, with a different text size on each.

**B2.5 — A reference library of difficult books (P1, M)** · was R9.1, PR-13
`tools/sample-library` has fixtures for right-to-left, fixed layout, MathML, SVG and wide tables.
- [x] Add poetry, footnotes in both EPUB styles, vertical Japanese, Greek and Cyrillic, a webtoon,
  a manga with spreads, a CB7, a two-column PDF and a scanned one. Each has a note on what to
  look for.
  *24 December 2026:* and Hebrew that doesn't say its pages go right to left. The notes are in
  [tools/sample-library/README.md](tools/sample-library/README.md). Each new one was
  opened in Chromium. That found the arrow keys skipping the rest of a chapter of vertical text in the
  browser, which is fixed: it moves by a screen, as the app does.
  Seen on the way, not fixed: in Literata, the breathing mark before a Greek capital is cut off when
  the word starts a line, because the mark hangs outside the text and the page is clipped there.
- [ ] Open a real publisher's textbook on the iPad and on Android.

**B2.6 — Pictures of every setting (P2, M)** · was R9.2, S5.2.1
- [x] An automated run opens the reference books at three sizes, in every font, three margins and
  both light and dark, and compares the screenshots with approved ones.
- [x] Golden tests cover each app screen in both themes, at tablet and phone size.

*Done 24 December 2026.* `web/e2e/settings-pictures.mjs` compares poetry, the textbook, Greek and Russian
in the four bundled fonts, on Paper and Night, in CI. Books in other scripts borrow the computer's
fonts, so they're left out. The app's `screens_golden_test.dart` draws 21 screens from a server's
recorded answers (`make app-screens`): the library, a book, a series, lists, notes, words,
statistics, settings, sign-in and the comic reader among them. It leaves out the pages for free comics
and outside catalogs, and the EPUB and PDF readers, which Readium draws. Like the other golden tests it
runs by hand (`make app-test`), because fonts are drawn a little differently on each system.
The settings' rows now show a splash when tapped, which their panel's colour used to hide.

**B2.7 — Do the defaults hold up? (P1, S)** · was R9.3, PR-15
- [ ] Three people read for 20 minutes on a phone, a tablet and a laptop without opening settings.
  Anything two of them wanted to change becomes a new default.
- [ ] The default size and margins suit an iPad mini in portrait.

**B2.8 — Phone and tablet browsers (P1, M)** · was SRV-21, S4.5.2
- [ ] The library and readers work in Safari on an iPhone, iPad and Mac, and in Chrome on Android:
  safe areas, browser toolbars that hide, the app's tap zones, and no accidental zoom or
  selection.
- [x] Playwright runs the same flows with iPhone and iPad profiles in CI.

*24 December 2026:* `web/e2e/touch.mjs` signs in, opens books from the library, turns pages by tapping,
hides the controls and turns the device, with an EPUB, Arabic, a picture book, a PDF and comics. CI
runs it in Chromium and in WebKit. On touch screens the browser now has the app's tap zones, from the
same cases (`design/tap-zones.json`): the sides turn pages and the middle shows or hides the controls.
Before, on a phone, a tap near the middle turned the page too, and in comics the controls couldn't be
hidden. Typing in a field no longer zooms the page on an iPhone, and a double tap doesn't zoom. Still
open: Safari itself, and Chrome on a real Android phone. WebKit in CI has no browser bars or safe areas.
WebKit's runs found two faults, fixed: near the side it gave one tap to the page and to the hidden
button there, which turned two pages, and a tap just after a chapter changed was lost. Opening a book
from its cover failed there four times and then passed without a change to the page, so the cause isn't
known: worth a look on a real iPhone.

**B2.9 — The server and desktop agree on every book (P1, M)** · was desktop EPUB-2, SD1.2.1
- [x] CI compares the manifests both produce for the sample EPUBs, against a running server.

*Done 24 December 2026:* `desktop/core/tests/manifest_parity.rs` (`make parity-test`) compares the reading
order, contents, printed pages, positions, languages, direction and word counts of every EPUB. It found
two differences, fixed on the desktop: a book that doesn't say which way its pages go counted as left to
right, so an undeclared Hebrew one turned the wrong way, and Japanese words were counted differently.
The desktop reads each book's details again once after this update.

---

## Epic 3 — Pages and type

**B3.1 — The book's own design, and a system font (P1, M)** · was R2.2
There are four bundled fonts, System and "Book's own". Literata with the publisher's styles off is
the default.
- [ ] Decide whether a book's own font becomes the default (see [Decisions](#decisions-needed)).
- [x] Add a **System** font. Grey out "Book's own", with the reason, when a book names no font.
  *21 December 2026:* **System** is in the font list on the web, the desktop and the app, and the
  server keeps it as a choice. It is `system-ui` on the web and the desktop, Roboto on Android
  and San Francisco on Apple devices. A book names a font when it carries a font file, declares one
  with `@font-face`, or asks for a family by name. Generic families such as `serif` don't count.
  The web and the app share these rules in [design/book-fonts.json](design/book-fonts.json)
  (`bookFonts.test.ts`, `book_fonts_test.dart`). When the book names no font, "Book's own" is
  greyed out, with "This book doesn't name a font, so it reads in Literata." under it, and a
  reader who had chosen it reads in Literata. In a browser, Persuasion from the sample library
  and a test book with no named font showed it greyed out with the reason, and the EPUB 3
  fidelity fixture, which names Noto Sans CJK JP, left it on. The app's list is checked in
  `reading_fonts_test.dart`. Readium quotes the family it's given. On an Android 16 emulator's
  WebView, a quoted `"sans-serif"` draws in Roboto. Not checked: the desktop app's own window, and
  `-apple-system` on an iPhone or iPad.
- [x] Text in a script the font lacks falls back per character, with no empty boxes.
  *21 December 2026:* on the web and the desktop, each reading font is now a quoted family
  followed by `serif` or `sans-serif`. This also fixed Source Serif 4: unquoted, it wasn't
  valid CSS, so the web had been showing it as Times New Roman. In Chromium, a test book with
  Latin, Greek, Cyrillic, Japanese, Chinese, Korean, Arabic, Hebrew, Devanagari, Thai and symbols
  showed every line in Source Serif 4, with the device's fonts for the rest, and no boxes. The app
  passes one family to Readium, and the WebView falls back per character from it. Not yet checked
  in the app with that book.

**B3.2 — Finer type controls in the app and on the web (P1, M)** · was R1.3, R1.4, R2.4, R2.5, R7.3, TXT-2, TXT-8
Letter, word and paragraph spacing and the shared presets sync between the web, the desktop and the
app. Presets a reader saves are kept only on the desktop.
- [x] The desktop's spacing controls and presets work in the app and on the web, and sync.
  *21 December 2026:* paragraph, letter and word spacing are now synced settings
  ([design/reading-settings.json](design/reading-settings.json), checked by the server, and
  `TestReaderSettingsAndReadingSpeed`). They appear under Customize on the web and in the app,
  and the desktop uses them as its defaults. 0 leaves the book's own spacing. The app doubles
  letter spacing for Readium, which halves it, so all three clients space text the same. Four
  presets are shared from the same file: Easier to read, Large print, Compact and Low light.
  Choosing one sets its values as ordinary choices, which sync. In a browser, the sliders and
  presets reached the page, and the server held the values afterwards. The app is checked in
  `reading_customize_test.dart`. Presets a reader saves on the desktop still stay on that device.
  A server older than this change refuses the new fields, so update the server first.
- [x] An **Easier to read** preset sets Atkinson Hyperlegible, wider spacing and no justification.
  *21 December 2026:* it sets Atkinson Hyperlegible, line spacing 1.9, letter spacing 0.04 em,
  word spacing 0.12 em, paragraph spacing 1 em, and turns off justification and hyphenation. It
  is the first preset on the web, the desktop and the app. Checked in a browser on Persuasion.
- [x] Bold Text on iOS and Android is followed, with a switch, using real bold weights.
  *21 December 2026:* when the system's Bold Text is on, the app asks Readium for weight 600.
  **Follow Bold Text** in the reading settings turns this off on that device. The bundled fonts
  are variable, and the app now declares each one at weights 400, 600 and 700. Before, it
  declared them at 400 only, so the WebView faked every bold, including bold in books. Covered
  by `reading_customize_test.dart`. Not yet checked on a device with Bold Text on.
- [x] Reset asks first when it would change more than three choices.
  *21 December 2026:* on the web, the desktop and the app, Reset to defaults asks first above
  three choices, offering **Reset** and **Keep my settings**. At three or fewer it resets at once.
  Checked in a browser with 7 choices (Keep, then Reset) and with 1, and in
  `reading_customize_test.dart`.
- [x] The web says when a book's own styles can't be switched off.
  *21 December 2026:* the browser can't switch them off, so Customize on the web says so, and
  says that the app can. The desktop's typography modes already explain which of the book's
  styles stay.

**B3.3 — Clean pages, whole tables (P0, M)** · was R3.2, PR-10, SRV-14
On tablets, Readium turns a wide table into one cell per line, and long lines of code wrap.
- [x] Wide tables and code scroll sideways in the app and on the web, from one shared stylesheet.
  *21 December 2026:* the stylesheet is [design/reader-pages.css](design/reader-pages.css).
  `tools/gen_tokens.dart` copies it into the web (`web/public/fonts/reader-pages.css`) and the
  app (`app/assets/reader/pages.css`), and `--check` fails if a copy is out of date. The web and
  the desktop add it to every page of a reflowable book. The desktop's security policy allows it,
  and the desktop no longer breaks words inside table cells. The app adds it through Readium's CSS
  injection, next to `paper.css`. Fixed-layout books don't get it. Checked in a browser on a test
  book at 820 and 1300 px. The 12-column table kept each row on one line and scrolled sideways
  (861 px of content in a 705 px column), and the long code kept its lines and scrolled. On an iPad
  simulator, a table with a header row still broke into one cell per line: a rule in the reader
  plugin's own stylesheet. `paper.css` now undoes it. The test table then kept its rows and columns,
  and the code its lines, on the iPad simulator and the Android emulator. Not checked on real devices.
- [x] Headings don't end a page, and single lines aren't stranded where the engine allows it.
  *21 December 2026:* in the same stylesheet, headings are kept with what follows, and
  paragraphs, list items and quotes keep at least two lines on each page. Checked in the browser
  that the rules apply. Whether a page honours them is up to the engine's columns.
- [x] Pictures fit the page whole, with their captions where possible.
  *21 December 2026:* pictures are limited to the page's width and height. A picture in a
  figure leaves room for a few lines of caption, and the figure isn't split across pages. On the
  web, the toolkit scales text with zoom, which also scaled Readium's own picture limit, so at
  119% text a tall picture ran past the page. The web now gives the page its zoom
  (`pageZoom.ts`), and the limit is divided by it. In the browser, a 3000 px tall figure is now
  823 px high, with its caption below it on the same 950 px page. Before, it was 979 px, and the
  caption fell to the next page. The app's Readium scales the root font instead, so it needs no
  zoom fix.
- [x] SVG figures open full screen like other images.
  *24 December 2026:* web, desktop and app, for SVG files and for drawings written into the page.
  Such a drawing keeps the look the page's styles give it. In the app the page itself draws the
  picture, because Flutter can't: a script (`app/assets/reader/drawings.js`) holds the tap and makes
  a PNG. Pictures with clear parts now show on white rather than black. Checked in Chromium with
  the textbook fixture (`web/e2e/reading-tools.mjs`), and the app's script in a page of its own as
  Android and iOS use it (`web/e2e/app-drawings.mjs`). Not checked: a phone or tablet, and the
  desktop's window. A drawing's text falls back to a system font when the book brings its own.

**B3.4 — Right-to-left and vertical books in the app (P1, L)** · was R3.4, F1.2
The web and the desktop passed the Linux checks for Arabic and vertical Japanese.
- [ ] Arabic, Hebrew and vertical Japanese books read and turn the right way on iOS and Android.
  *21 December 2026:* Android done; iOS not yet checked. On an Android 16 tablet emulator, with
  test books made for this, Arabic and Hebrew start at the right. Their columns run right to left,
  and a tap on the left turns forward. Vertical Japanese is set vertically and starts at the right.
  Readium for Android always scrolls vertical text and ignores taps on it, so taps there only
  showed the controls. Now an injected script (`app/assets/reader/vertical-taps.js`) scrolls the
  text a screen at a time on an edge tap, keeping a line of overlap. At a chapter's start or end
  it lets the tap through, and the app turns to the next or previous chapter (`EdgeTaps` in
  `tap_zones.dart`). Checked on the emulator: two forward taps moved two screens, and taps went
  back past the start of chapter 2 to the end of chapter 1 and forward again. A tap in the middle
  still shows the controls. Swipes couldn't be checked: on this emulator, adb swipes turn no book,
  left to right or not. The progress slider stays left to right, as on the web. Covered by
  `rtl_vertical_test.dart`.
- [x] Right-to-left fixed-layout books show paired pages on Android, where they show one today.
  *21 December 2026:* the app's Android manifest now sets `supportsRtl`. Readium sets a
  right-to-left layout on its pager for these books, but Android ignored it without that flag, so
  the two pages sat left to right. Readium's changelog leaves the flag to apps. Auto now shows two
  pages in landscape, as on the web. On the emulator the cover showed alone on the left (the
  right-hand page in a right-to-left book), then 3 | 2, 5 | 4, 7 | 6. Taps on the margins beside
  the pages now turn a whole spread. The plugin turned a fixed-layout book one page of the
  reading order at a time, so from 3 | 2 "forward" went to page 3 and nothing moved. This also
  affected left-to-right spreads. Covered by `rtl_vertical_test.dart`; left-to-right spreads were
  not rechecked on the device.

**B3.5 — Fixed-layout zoom that stays (P2, M)** · was R3.5, F1.2
- [ ] The app can fit a fixed-layout page to the width, and remembers its zoom per book, as the web
  does. Checked on iOS.
  *21 December 2026:* left for now. flutter_readium can't read or set a fixed-layout page's zoom
  on either system: the pinch happens inside Readium's own view. It needs either the app's own
  zoom around that view, or a change to the plugin (B5.5).

**B3.6 — Settings for one book (P2, M)** · was S5.1.1
The desktop separates this book from the defaults.
- [x] In the app and on the web, "Use for this book only" keeps a size, font or theme for one book
  and syncs it. Reset returns it to your defaults.
  *24 December 2026:* every reading setting but the theme's schedule, which stays yours. Only what
  was changed is kept for the book, so the rest still follows your settings; the switch turned off,
  or **Reset to your settings**, gives it up. It syncs with your other items (`/api/me/items`, kind
  `reading`), the newest change wins, and changes made offline are sent later. Checked in Chromium
  with two separate browsers (`web/e2e/reading-tools.mjs`). The app has tests
  (`book_settings_test.dart`) but hasn't been tried on a device. The desktop keeps its own
  book settings on the computer, as before, and doesn't sync them.

**B3.7 — Change the text size without opening settings (P1, S)** · was R1.5, PR-18
- [ ] A pinch on an EPUB page, or Ctrl and the plus or minus key on the web, changes the size one
  step and keeps your place. A small label shows the new size.
  *24 December 2026:* built on every client; the app's pinch still has to be tried on a phone or
  tablet. On the web Ctrl (or ⌘) with + or − changes the text instead of the browser's zoom in an
  EPUB that reflows, and with 0 goes back to the usual size; so do + − and 0 alone, a pinch on a
  trackpad or touch screen, and Ctrl with the wheel. On the desktop Ctrl + and − still zoom the
  window, so there it's the keys alone. In the app a pinch or a keyboard's Ctrl (⌘) with + − 0. The
  page goes back to the same words afterwards. Checked in Chromium, the touch pinch with simulated
  fingers (`web/e2e/reading-tools.mjs`); the app has tests (`page_taps_test.dart`).

**B3.8 — Page colours of your own, and by time of day (P2, M)** · was SRV-18, THM-3 · partly new
The desktop has palettes you can edit and share.
- [x] Custom page and text colours work in the app and on the web, warn about poor contrast, and
  sync.
  *21 December 2026:* done for the web and the Android app; iOS not checked. A new page theme,
  Custom, uses the reader's own page and text colours. They sync as `pageColors` with the other
  reading settings, and the server rejects anything but #RRGGBB. The reading settings keep a
  Custom swatch and one row, "Custom colours and schedule", which opens a Page colours window.
  That keeps the sidebar short. Editing a colour there picks Custom. The web uses the browser's
  colour pickers; the app uses hue, saturation and lightness sliders and a hex field. Below 4.5:1
  (WCAG AA) both warn, e.g. "Contrast 1.6:1: text may be hard to read." While the colours are that
  poor, the reader's controls and the window switch to black or white text, so the colours can
  still be put right; the page keeps them. Checked in Chromium at 1300 px: the page took the
  colours, the warning showed at 1.6:1, the controls stayed white, and the server stored them.
  Checked on the Android tablet emulator: the colours synced from the web, the warning showed,
  the controls stayed legible, and fixing the text colour restored the page. Covered by
  `server_test.go`, `pageSchedule.test.ts`, `page_schedule_test.dart` and
  `page_colours_window_test.dart`. The desktop keeps its own palettes for the app's look.
- [x] *New:* a schedule changes the page theme and warmth at set times or at sunset. Sunset uses a
  place you choose, never your location.
  *21 December 2026:* done for the web and the Android app; iOS not checked. In the Page colours
  window, "Change by time of day" sets a Day and a Night look: a page colour, including Custom,
  and a warmth each. They switch at set local times, or at sunrise and sunset for a place
  chosen from 61 cities or typed in as latitude and longitude. Sunrise and sunset are worked out
  on the device (the Almanac for Computers method). Five almanac cases in
  `design/reading-settings.json` check the web and the app to within 4 minutes, including polar
  night and midnight sun in Tromsø; both agree within a minute. While a schedule is on, the
  page swatches and warmth are greyed out. A caption says "Night now · day from 3:47 PM". The
  open reader switches at the change. The schedule syncs as `themeSchedule`. Checked in
  Chromium: set times turned the page to Night and then to Custom. With Tokyo picked, the window
  said it was night there, with day from 3:47 PM local time, matching Tokyo's 06:47 sunrise. The
  emulator picked up the same schedule from the server.

**B3.9 — Fonts of your own (P2, M)** · was SRV-18, TXT-7
- [ ] An admin uploads a font (TTF, OTF or WOFF2), and it appears in the web and app font lists.
  The app downloads it once for offline use.
  *21 December 2026:* done on the web and Android; iOS builds and opens books in a simulator, but an
  uploaded font hasn't been seen in a page there. The
  admin page has a Fonts section (add, list, remove; 10 MB each). A TTF, an OTF and a WOFF2 each set
  a book's text in Chromium and on the Android tablet emulator (landscape). The app downloaded each
  once, and the TTF still worked after a restart with the server stopped. Tests cover the upload
  rules, a failed download, offline and removal. A removed font falls back to Literata. A font that
  arrives while a book is open can be picked the next time a book opens.
  Limits: Readium only loads the app's own assets, so Android needs version 11; older ones don't
  list uploaded fonts. Each file is one face, so bold and italic are made from it. The app's list
  shows a WOFF2's name in the app's own face. The desktop keeps its own fonts (B3.2).
  On iOS, `ReaderBundle` in `AppDelegate.swift` gives Readium the kept files. Still to check on an
  iPad: a book in each font format.

**B3.10 — Better choices on small tablets (P1, S)** · was PR-15, R2.3
- [x] Decide the width below which **Pages: Auto** keeps one page, so an iPad mini held sideways
  doesn't get two narrow columns. The web follows the same rule.
  *21 December 2026:* 1150 points, for text, in the app and on the web
  ([design/spreads.json](design/spreads.json), `minTextWidth`). The iPad mini and the 9.7 and
  10.2-inch iPads held sideways get one page; 11-inch iPads and larger keep two. Comics and
  fixed-layout books still pair from 900, because their pages scale to fit. Checked on the Android
  emulator at 1133 × 744 and 1180 × 820, and in Chromium at those sizes and at 1149 and 1150.
  **Two pages** can still be chosen.
- [ ] Normal margins hold about 66 characters at larger sizes on the iPad, where they run short.
  *21 December 2026:* fixed in the app. The stylesheet reaches an iPad simulator, but line lengths
  haven't been measured on an iPad. The screen ran out of width while
  the side margins stayed fixed; now they give way first, down to 16 points. On the Android emulator
  at an iPad mini's size, upright, full lines averaged 62, 62, 62, 60.5 and 54 characters at 17, 19,
  21, 23.5 and 26 px (before: 62, 62, 60.5, 54 and 50). Line breaks cost about 4 of the 66. Phones
  keep their margins. Readium's stylesheet also stopped every line near 80 characters, so Slim and
  Minimal couldn't fill one wide page; `paper.css` lifts that (Minimal 79 to 114, Slim 78 to 90).
  *24 December 2026:* the web's margins give way too. In Chromium at 744 × 1133, full lines
  averaged 63, 63, 60 and 55 characters at 19, 21, 23.5 and 26 px (before: 63, 60, 55 and 48, with
  the same book). Still open: measuring lines on an iPad.

**B3.11 — Reading aids (P2, M)** · New
- [ ] A reading ruler dims the page except for a band of one to five lines. It moves with a tap, a
  key or the page turn.
  *24 December 2026:* built on every client, for text that reflows; a phone or tablet still has to
  show it. Up and down move it, and past the page's last line they turn the page; a tap brings it to
  a line. A picture has it to itself. In the app a page script does it (`app/assets/reader/aids.js`),
  with the web's rules and test cases (`web/src/reader/ruler.test.ts`). Not for vertical text.
  Checked in Chromium, the app's script too (`web/e2e/app-aids.mjs`).
- [ ] Automatic scrolling in scroll layout, with speed and pause within reach, for hands-free
  reading. It also works for vertical comics (B8.2).
  *24 December 2026:* built on every client; the app's still has to be tried on a phone or tablet. A
  small bar on the page has the pause and ten speeds, 10 to 149 points a second, and Space starts and
  pauses. It waits a moment at a chapter's end and then goes on, and lets a finger or the wheel move
  the page meanwhile. The app keeps the screen awake while it scrolls. Checked in Chromium with a
  book and a comic; the app's comics have a test (`reading_aids_test.dart`).
  Its bar goes away while a book is read aloud (B15.5), which moves the page too.
  Both are kept on each device. Not tried: Safari, Firefox and the desktop's window.

**B3.12 — A page turn for EPUBs (P2, M)** · was R4.1, TAB-4 · after B5.5
Slide and None work for comics and Android PDFs. EPUBs always turn at once in the app.
- [ ] EPUBs can slide. A soft fade is offered everywhere, and Reduce Motion never shows movement.
  *24 December 2026:* built on every client, for EPUBs, comics and PDFs; the app's still has to be
  tried on a phone or tablet. EPUBs, and every book on the web, turn at once until you choose, as
  before. Readium turns the page itself on a tap in the text, always at once, so when a slide or fade
  is chosen the page script holds taps at the sides for the app. On iOS, look for the controls
  flashing at such a tap. PDFs on iOS don't slide whatever Readium is asked. With Reduce Motion the
  slide isn't shown and the fade, which moves nothing, still is; an e-ink screen shows neither.
  Checked in Chromium with an EPUB, a comic and a PDF, with and without Reduce Motion.

---

## Epic 4 — Finding your way in a book

**B4.1 — The app's reading tools on the web and desktop (P0, M)** · was SRV-14, R4.3, R4.4, A1.5, PAR-4
The shared reader jumped away for a footnote, with no way back.
- [x] Footnotes and endnotes open over the page, with **Go to note**.
  *23 December 2026:* web and desktop. All of B4.1 was tried in Chromium against a temporary
  server (`web/e2e/reading-tools.mjs`) and in the desktop's window on Linux (WebKitGTK), with test
  books from `make_fixtures.py`. Firefox, Safari, macOS and Windows were not tried.
- [x] After any jump, a Back pill returns to where you were, across several jumps.
  *23 December 2026:* web and desktop; Backspace does the same.
- [x] Printed page numbers show for EPUBs and PDFs that have them, and Go to page uses them.
  *23 December 2026:* web and desktop. The desktop's own EPUB reader now reads page lists from
  EPUB 3 and EPUB 2 files (`desktop/core/src/epub.rs`).
- [x] A click on a picture opens it full screen with zoom.
  *23 December 2026:* web and desktop. Wheel, pinch, double-click, drag and the keyboard zoom and
  move it; pinch wasn't tried on a touch screen.
- [x] The rules run from test cases shared with the app, as spreads and look-up already do.
  *23 December 2026:* [design/reading-tools.json](design/reading-tools.json), run by
  `readingTools.test.ts` and `reading_tools_test.dart`.

**B4.2 — Bookmarks and page notes everywhere (P0, M)** · was V1.6, R4.5, PAR-4, A1.5
Only the server and app synced them. The web showed none, and the desktop kept its own on one computer.
- [x] The web reader and the desktop add, name, list and remove bookmarks and page notes in every
  format, through the server's existing endpoint.
  *23 December 2026:* tried with an EPUB, a PDF and a comic in Chromium and in the desktop's
  window, also after a restart; a fixed-layout EPUB in Chromium only. A new `GET
  /api/books/{id}/marks` lists a book's marks. The app can name bookmarks too (tests only). Notes on
  selected text in the desktop sync since B7.6.
- [x] A marked page shows a corner sign on every client.
  *23 December 2026:* a ribbon for a bookmark and a slip for a page note, wherever on the screen
  the mark is. In the app a comic was tried in a widget test; the EPUB page reports how much of it is
  shown through a new script (`app/assets/reader/screen-span.js`), which has tests but was not tried
  on a phone or tablet.
- [x] The desktop sends its existing bookmarks the first time it syncs. Those on books that are
  only on this computer stay here.
  *23 December 2026:* its page notes too, from the profile and from older backups
  (`restored_server.rs`, `notes.rs`, `catalog_stories.rs`). Signing in was tried against a temporary
  server: a bookmark went up and one from the web came down.

**B4.3 — Printed page numbers in the app's EPUBs (P1, S)** · was PR-5
- [x] Go to page is in Contents as well as the footer.
  *21 December 2026:* above the chapters, for every format that has Contents. Checked on the
  Android emulator beside the page; the phone's sheet has a test only.
- [x] The footer shows the printed page for EPUBs with a page list, as it does for PDFs.
  *21 December 2026:* done on Android and iOS. The footer reads "Page 213 · 14 of 300", or
  "Page 213–214" when a page starts partway down the screen. Contents and the Back pill use the same
  numbers. An injected script (`app/assets/reader/printed-page.js`) reports which ids are on the
  screen, and the app finds the pages among them. Checked on the Android emulator with a test book
  (`printed_pages` in `tools/sample-library/make_fixtures.py`), in pages and scrolling: roman numerals,
  pages that run on into the next file, plain anchors and hidden markers. Go to page used to open
  the chapter's start when the book hides its page markers; now it opens the page. Fixed-layout
  books take the number from the file, which has a test only. Bookmarks, notes and search
  results still give the app's own page numbers.
  On iOS, flutter_readium 0.10.1 accepts injected CSS and scripts but never adds them to the page, so
  `paper.css` and `pages.css` (B3.3, and the line length in B3.10) didn't reach the iPad either. Now
  the app writes the plugin's own page script with ours after it, and `ReaderBundle` in
  `AppDelegate.swift` gives the plugin that file (`ios_page_script.dart`, `page_files.dart`). The
  script was checked in WebKit 27.2 on Linux with Readium's stylesheets: every screen of the test
  book, in one and two columns, scrolling and right to left, had the right pages, and fixed-layout
  pages were left alone. Then checked on an iPad Air 11-inch simulator (iOS 27.2), not a real iPad:
  the footer and the Back pill matched the printed pages in the text, a book without a page list
  still read "Page 3 of 15", and lines ran nearly edge to edge with Minimal margins. A fixed-layout
  book wasn't tried there.

**B4.4 — Contents that shows where you are (P1, S)** · was R4.6
The shared web contents already nests sections and marks the current one.
- [x] In the app, sections nest under their chapter and each shows its page number.
  *23 December 2026:* by the number a PDF prints; EPUB sections give the app's own page number.
  Widget tests and their pictures only, not a device.
- [x] Each chapter shows its length or time to read on every client.
  *23 December 2026:* minutes at your reading speed, or pages in comics, PDFs and fixed layouts.

**B4.5 — Choose what the footer says (P2, S)** · was R4.2, PR-17
- [x] A tap switches between page, minutes left in the chapter, time left in the book, percentage
  and nothing. The choice is remembered.
  *23 December 2026:* every client, each device keeping its own choice. The right of the footer
  switches; the page number on the left still opens Go to page. Tried in Chromium; the app has a
  widget test (`reader_page_test.dart`).

**B4.6 — Dictionary and translation (P1, M)** · was R4.7, F6.2, PAR-5, desktop DICT-1 · partly new
Without a dictionary installed, iOS shows its own, macOS opens Dictionary, and other devices open
Wiktionary or another app.
- [x] macOS opens its Dictionary app.
  *21 December 2026:* checked on a Mac with a debug build in a scratch profile: **Look up** opened it.
- [x] Dictionary files you install (StarDict) work offline on Android, the web and the desktop, in
  a small panel over the page.
  *21 December 2026:* an admin adds them on the admin page, and the app downloads them by itself, as it
  does fonts, so they work offline there and on iOS too. The web asks the server. The desktop adds its
  own from Settings. Archives can be .zip, .tar, .tar.gz, .tar.bz2 or .tar.xz. Look-up also
  tries simple English word forms (hours, hour), from [design/lookup.json](design/lookup.json).
  Checked with two small test dictionaries in Chromium, on the Android tablet emulator with the server
  unreachable, on an iPad simulator, and on the desktop on Linux and a Mac. Not tried with a large
  published dictionary, and the desktop's file picker hasn't been clicked through.
- [ ] *New:* **Translate** a selection through the system's translator. Where there is none, it
  opens a service you choose, after asking once before any text leaves the device.
  *21 December 2026:* on Android it uses an installed translator (Google Translate, DeepL or
  Microsoft); otherwise it asks once, then opens Google Translate, DeepL or Bing. Asking first was
  checked on the Android emulator, in Chromium and on the desktop; no translator app was installed to
  try. The desktop always uses a service, on macOS too. iOS keeps the Translate in its own menu.
  Still to do: on an iPad, press and hold a word and see Translate and Look up in that menu.
- [x] On Android, the selection clears when search opens over it. Look up is checked on iOS.
  *21 December 2026:* it clears for search and for Look up, checked on the Android emulator. On an iPad
  simulator Look up showed the panel, and **System dictionary** opened Apple's, which has nothing
  installed there. The check ran the menu's action, without a finger on the menu.

**B4.7 — Words you looked up (P2, M)** · New
- [x] Looked-up words are kept with their sentence and book, if you turn it on.
  *21 December 2026:* **Keep words I look up** is off at first and set on each device. Words sync
  between the web and the app. The desktop keeps its own on that computer, in its backups. Checked in
  Chromium, on the Android emulator (a word kept with no server reached it later) and on the desktop
  on Linux and a Mac. On iOS only the switch was seen.
- [x] A list reviews them as flash cards and exports to CSV for Anki.
  *21 December 2026:* **Words** is linked from the library on the web and desktop, and from Notes and
  Settings in the app. A word you know comes back after longer and longer gaps; one you miss comes
  back in the same review ([design/words.json](design/words.json)). Cards were checked in Chromium, on the Android emulator
  and on the desktop. The CSV was checked in Chromium, and up to the share sheet on Android. It hasn't
  been imported into Anki, and the desktop's save window hasn't been tried.

---

## Epic 5 — Turning pages, keys and windows

**B5.1 — Keyboards and page turners (P0, M)** · was TAB-2
The app has no keyboard support. Page turners send arrow or Page Up and Page Down keys.
- [x] Arrows, Space, Page Up and Page Down turn pages in every format, the right way for
  right-to-left books. Home and End go to the ends of the chapter.
- [x] Shortcuts open search, Contents and bookmarks and change the theme; Esc closes a panel. The
  system's shortcut list shows them.
- [ ] Nothing fires while you type. Checked with a keyboard case and one cheap Bluetooth remote.

*21 December 2026:* the app, on Android and iOS. The letters are the web reader's, and **?** lists
them. On the Android tablet emulator, with a virtual Bluetooth keyboard and remote: text, scrolled,
Arabic, vertical Japanese and right-to-left fixed-layout EPUBs, a comic and a PDF. Typing in search
turned no pages, and Android's own shortcut list showed the keys. Vertical text used to jump a whole
chapter on a key; it now moves by a screen. On an iPad Air simulator the app's key commands were run
from inside the app (a text and an Arabic EPUB, a PDF and a comic), so key presses themselves are
unproven there. **Not checked:** a real keyboard case or remote, and the list an iPad shows while
Command is held.

*24 December 2026:* in a text field only Esc and the search key (Ctrl or Command and F) are still the
reader's, as on the web; the bookmark and text size keys used to fire there too. On an iPad the Ctrl
keys are left to the text. A field in the book's own page, as in a quiz, counts as typing. Every
shortcut was pressed in a field beside a comic (`reader_page_test.dart`), and the page script was
tried in Chromium (`web/e2e/app-aids.mjs`). Still open: a real keyboard case and remote, in
[the release checks](docs/release-checks.md#and-on-each-kind).

**B5.2 — Volume buttons turn pages on Android (P1, S)** · was PR-16, TAB-3, R4.1
- [x] Off by default, and only while a book is open.

*21 December 2026:* Android app, in Reading settings. Turned pages in an EPUB and a PDF on the
emulator; with no book open the buttons still change the volume.

**B5.3 — Choose your tap zones (P2, M)** · was TAB-1 · after B5.5
- [x] **Sides** as now, **Either side turns forward** for one hand, or **Off**.

*21 December 2026:* the app: **Tap the sides to** turn either way, turn forward, or do nothing, kept
per device. It needed no change to the plugin. Checked on the Android emulator in text and
right-to-left fixed-layout EPUBs, and "do nothing" in a comic and a PDF; all three in a text EPUB on
the iPad simulator. **Not checked on a device:** "turn forward" in a comic or a PDF (unit tests
only). A link right at the side of a fixed-layout page doesn't open unless the usual zones are set.
Seen on the way, and older than this: in a right-to-left fixed-layout book on Android a slow swipe
forward doesn't turn the page; a quick flick does.

**B5.4 — Trackpad and mouse in the app (P2, M)** · was TAB-19
- [x] The pointer hides while still, a scroll turns pages, covers respond to hover, and a
  secondary click opens a book's menu.

*21 December 2026:* the app. Checked with a virtual mouse on the Android emulator: an EPUB, a comic
(Ctrl and the wheel zooms, the wheel alone moves about a zoomed page) and the library. iPadOS hides
a still pointer itself. **Not checked:** any trackpad, and anything of this on an iPad.

**B5.5 — Decide on a fork of flutter_readium (P0, S)** · New: a spike gathering limits found separately
These all wait on changes inside the plugin: tap zones and slides for EPUBs (B5.3, B3.12), dark PDF
pages and fit-page on Android (B6.2, B6.3), and fixed-layout zoom that the app can set and keep
(B3.5). Clearing a selection on Android (B4.6) and right-to-left pairs (B3.4) turned out to
need no change to the plugin.
- [x] List each change, its size on each system, and whether the plugin's maintainers would take
  it. Decide between sending them upstream, keeping a small fork, or living without.
- [x] If it's a fork, pin it and write down how to follow new releases. *(No fork, so nothing to pin.)*

*21 December 2026:* the spike says **don't fork**. Most of the list needs no change to the plugin,
or a small one that could go upstream.

| Wanted | Where the limit is | Size | Then |
|---|---|---|---|
| Tap zones (B5.3) | Nowhere | — | Done in the app |
| Slides for EPUBs (B3.12) | The plugin's Dart side drops the `animated` flag that its native side takes | One line on each call | Send upstream. The app already works round it |
| Fit page on Android (B6.2) | Readium ignores "page" but offers a hook to set it (`onConfigurePdfView`), which the plugin leaves empty | A few lines in the plugin | A report is drafted in [docs/upstream](docs/upstream/flutter-readium-pdf-fit-contain.md), not filed. Done from the app since, with no change to the plugin |
| Dark PDFs (B6.3) | The plugin has no such setting. On Android the same hook, or a colour filter on the view, would do | Small on Android; iOS not looked at | Done from the app since, on both. Upstream has an open request, #386 |
| Fixed-layout zoom (B3.5) | Readium's Kotlin zoom view is `internal` | Medium | The app's own zoom, or live without |

The plugin releases about weekly and merges outside pull requests, some the same day and some after
three weeks, so small changes sent there have a fair chance. Nothing has been sent.

**B5.6 — Split View, Stage Manager and split screen (P1, M)** · was TAB-11, F8.4
- [ ] The app works at any window size, keeps its place through resizing (B2.3), and moves between
  one and two pages by the usual rule. Checked beside Notes on an iPad and in Android split screen.

  *21 December 2026:* works in Android split screen on the emulator, side by side and stacked, with
  an EPUB, a PDF, a comic and the library. Four things were fixed: an EPUB lost its place when only
  the height changed; small covers overflowed on a narrow shelf; white bands showed around the page
  in a split window; and the bottom bar hid the top of the last line, in any window. An EPUB went
  through four stacked splits and back without moving. On the iPad simulator the app's window was
  resized from inside the app, and an EPUB, a PDF and a comic kept their place. Still open: beside
  Notes on an iPad, in real Split View and Stage Manager.

  *24 December 2026:* every screen of the app, and a comic with each of its panels, is now resized
  through eleven windows from 280 to 1366 points wide, at the usual text size, at a large one and with
  the keyboard up (`window_sizes_test.dart`). A comic keeps its page and pairs pages by the shared
  rule. It found long choices and **Go to page** running out of small windows, both fixed, with the
  app's other short dialogs. iPadOS 26 puts a window's close and resize buttons over the top left
  corner, where Back is, so in a window the app now starts below them. Seen on an iPad Air simulator
  with iPadOS 27.2, upright, with an EPUB: in a small window Back is clear of the buttons and works,
  and full screen nothing moves. iPadOS 26 itself wasn't tried. Still open, in
  [the release checks](docs/release-checks.md#and-on-each-kind): beside Notes on a real iPad, in a
  window and in Split View.

**B5.7 — Two books at once (P2, M)** · was TAB-12
- [x] Spike first: can Flutter open a second window on iPadOS and Android? If so, each window keeps
  its own book and place. *(No, so there's nothing to build for now.)*

  *21 December 2026:* spike stopped partway, at the owner's word. Android can open a second window
  of the app, with its own library and book. But flutter_readium keeps one open book for the whole
  app: once the second window opened an EPUB, the first one's page went blank and stayed so. Its iOS
  code also holds a single book. Comics are drawn by the app itself and don't share that limit, but
  two comics side by side weren't tried. iPadOS wasn't tried: Flutter's template turns multiple
  windows off (`UIApplicationSupportsMultipleScenes`), as this app does.

  *24 December 2026:* spike finished, from the documentation and the plugin's code; nothing new was
  run. On iPadOS Flutter itself doesn't fully support several windows yet. On both systems
  flutter_readium 0.10.1 keeps one open book for the whole app, so a second window could hold only a
  comic. Until both change, the second book can be open in a browser beside the app. The details, and
  what to look for before trying again, are in [docs/spikes/two-windows.md](docs/spikes/two-windows.md).

---

## Epic 6 — PDFs

**B6.1 — The Android landscape bug (P0, S)** · was PR-9
- [x] Reproduce the PDF that drew below its frame on 9 December. Fix it or report it to the plugin,
  with a test file in the sample library.

  *21 December 2026:* fixed in the app, with no change to the plugin. Readium's Android PDF view
  ignores "fit page", so in landscape a page filled the width and ran off the screen. The app now
  sets the fit itself through a hook Readium leaves for it. Checked on the Android 16 tablet
  emulator. The test file is `field-guide.pdf` in the sample library. The report in
  [docs/upstream](docs/upstream/flutter-readium-pdf-fit-contain.md) is still only a draft.

**B6.2 — Fit and zoom for PDFs in the app (P1, M)** · was PR-10, TAB-13, F1.1 · after B5.5
- [x] Choose fit page or fit width on both systems. Android always fits the width today.
- [ ] Pinch, double-tap and panning work on real tablets. A two-column page is readable in
  portrait.

  *21 December 2026:* **Page fit** in Reading settings, kept per book. On the Android emulator,
  double-tap zooms in steps and dragging moves the page, and a two-column A4 page is readable in
  portrait, more so with its margins cropped. Still open: pinching, and all of it on a real tablet,
  in [the release checks](docs/release-checks.md#and-on-each-kind). Nothing is left to build
  (24 December 2026).

**B6.3 — Dark PDF pages (P1, M)** · was PR-11 · after B5.5
- [x] With a dark theme, PDF pages can go dark while figures keep recognisable colours, in the app,
  on the web and on the desktop. Where a view can't do it, the page dims instead.

  *21 December 2026:* **Dark pages**, on by default with the dark page colours. Paper takes the
  theme's page colour, text its ink colour, and figures keep their hues. The app and the web share
  one rule and its test cases (`design/pdf-colours.json`). Seen on the Android emulator, the iPad
  simulator and in Chrome. The desktop uses the web's reader but wasn't opened to check.

**B6.4 — Crop the margins (P1, M)** · New
Wide margins make scanned books and papers small on an 8-inch screen.
- [x] Cropping finds the text area by itself, can be adjusted by hand, and treats left and right
  pages separately. It's remembered per book and never changes the file.

  *21 December 2026:* **Crop the margins** in Reading settings, with **Adjust the margins** for odd
  and even pages. It's remembered on each device, not synced. Checked on the Android emulator, the
  iPad simulator and in Chrome; not opened on the desktop.

**B6.5 — Highlights in PDFs on the web and desktop (P1, M)** · was SRV-15, desktop ANN-1
The desktop saves quotes from PDFs on one computer. The web draws the text layer but can't mark it.
- [x] Select text to highlight it or add a note. It syncs with the page and the text's position.
- [x] The app lists these highlights and opens their page, even before it can draw them.

  *21 December 2026:* checked in Chrome. Highlights made there show in the Android app in the same
  place, cropped or not, and a tap on one in the app's list opens its page. **Select passage** does
  the same from the keyboard. On the desktop, PDFs from a server should sync the same way, as they
  use the same reader and store, but that wasn't tried. Quotes on local PDFs stay there (B7.6).

**B6.6 — Highlights in PDFs in the app (P2, L)** · was PR-14, F1.1 · after B6.5
Readium's Android PDF library has no text selection, so this needs another PDF view or text from
the server.
- [x] Spike iOS and one other Android view, with the cost of each.
- [ ] Then select, highlight and add notes as in an EPUB.

  *21 December 2026:* neither system needed another PDF view.

  | | How | Cost |
  |---|---|---|
  | iOS | PDFKit, which Readium uses, already selects text. The app adds its own menu items and draws the highlights | Small. The menu needs iOS 16 |
  | Android, chosen | Android's own PDF library finds the text; the app draws the selection, handles and menu over Readium's view | Medium. Needs Android 15, or 12 to 14 with recent system updates. Others still show and list highlights but can't select |
  | Android, not taken | Replace Readium's view with `androidx.pdf` | Large: the fit, cropping, dark pages, page turns and place would all be built again |

  Quote, Note, Look up, Search in book and Copy work on the Android emulator, with Translate, in
  both layouts and while zoomed. Selections take whole words, and the handles adjust by letter. A
  tap on a highlight opens it. A release build works too. On the iPad simulator the menu, a quote, a
  note and a tap on a highlight work, but the menu was opened from code. Still open: selecting with a
  finger on an iPad, and any real tablet, in
  [the release checks](docs/release-checks.md#and-on-each-kind). Nothing is left to build: Epic 7
  added underlines, and highlighting with a pencil (24 December 2026).

**B6.7 — A text view of a PDF (P2, M)** · New
The desktop has a Page text panel.
- [x] The app and web can show a text PDF as flowing text in your reading font, page by page, and
  say plainly when a scan has none.

  *21 December 2026:* **Page text** in the reader's bar, on all three. Lines are joined into
  paragraphs by a rule the app and web share (`design/pdf-text.json`). Turning a page there turns
  the PDF too. Checked on the Android emulator, the iPad simulator and in Chrome. The desktop has the
  web's new view in place of its plain text box, not opened to check. Its release check was changed
  to match and not run. An older Android without its own PDF text asks the server.

**B6.8 — Text from scans (P2, L)** · was desktop OCR-1
- [x] Optional text recognition on your own machine makes scans searchable. It can be cancelled,
  its text deleted, and the file is never changed.

  *21 December 2026:* the server reads scans with Tesseract, which the Docker image now has. An admin
  starts it from **Page text** in the browser, watches it, stops it, goes on, or deletes the text.
  The text then shows in **Page text** and in search, on the web and in the app. In the container,
  six scanned pages took 17 seconds and every page was found; the file's checksum didn't change.
  The image grew from 21.5 to 43 MB, with English; other languages are a build setting
  (`OCR_LANGUAGES`). The ARM image was built and its files checked, but not run. Recognised words
  can't be highlighted on the page yet, and scans in the desktop's own library aren't covered.

---

## Epic 7 — Highlights, notes and study

**B7.1 — Notes from every book, everywhere (P1, S)** · was F6.4, F5.5, SRV-17, SA-4
The app has this page and exports every book's notes as Markdown in a zip.
- [x] The same page on the web and desktop: search, filters by book and colour, and Export all.
  *23 December 2026:* **Notes** in the header, from the new `GET /api/notes`. The filters and the
  Markdown files are the app's, with the cases in `design/notes.json`. Tried in Chromium
  (`web/e2e/notes.mjs`) and in the desktop's window on Linux, where the save dialog itself wasn't.
- [x] The app's page also filters by colour.
  *23 December 2026:* page notes have no colour, so a colour leaves them out. Tried in a widget test,
  not on a device.

**B7.2 — Longer notes (P2, S)** · was SRV-17
- [x] Notes keep line breaks, bold, italics, lists and links, shown the same on every client.
  *23 December 2026:* they are written as Markdown, with buttons beside the note, so exports have them
  too. The web, the desktop and the app follow `design/note-text.json`. Tried in Chromium, and in the
  app's widget tests.

**B7.3 — Highlights your way (P2, M)** · New
- [x] Name the colours ("Definition", "Disagree") and add an underline style.
  *23 December 2026:* **Name colours** is on the Notes page. The names are kept in the account and are
  in the exports too. An underline is drawn in EPUBs and PDFs on every client.
- [x] Tag notes, and filter by tag across books.
  *23 December 2026:* highlights and page notes take tags, and a client from before them leaves them
  as they are. The rules are in `design/notes.json`. Tried in Chromium and on the desktop, and in the
  app's widget tests; the app's drawn underlines weren't tried on a device.

**B7.4 — Notes in and out (P2, M)** · was F5.5, SA-5
- [x] Export to a Readwise CSV, or into an Obsidian folder kept up to date.
  *23 December 2026:* both. **Export for Readwise** is on the Notes page of every client. The desktop
  keeps a Markdown file for each book in a folder you pick while it is open; what you write around the
  notes in a file stays (`desktop/QUOTES.md`). The folder was tried in the desktop's window on Linux,
  without its folder dialog. The CSV has the columns Readwise takes, but wasn't sent to Readwise.
- [x] Import highlights from Kindle's `My Clippings.txt` and from KOReader, matched to your books,
  with a preview before anything is saved.
  *23 December 2026:* **Import…** on the Notes page of the web and desktop, for EPUBs and PDFs. It
  takes KOReader's JSON export and its `metadata.*.lua` files. Quotes that aren't in your copy are
  listed and left out, and a file brought in twice adds nothing twice. Tried in Chromium with files
  made for it (`web/e2e/notes-import.mjs`), not with ones from a real Kindle. In a PDF, an imported
  quote opens its page but isn't drawn on it.

**B7.5 — Highlight with a pencil (P1, L)** · was TAB-17
- [x] Spike first: does the plugin tell a pencil from a finger?
  *23 December 2026:* flutter_readium 0.10.1 doesn't, but it needn't: Flutter sees each touch before
  the plugin's view, with its kind, and can keep it from the page.
- [ ] Dragging a pencil across text highlights it at once. Tapping a highlight opens its note.

  *23 December 2026:* written for EPUBs and PDFs on iOS and Android, with **Undo** after each one. A
  finger's touches, and a pencil's tap or long press, go to the page as before
  (`app/lib/reader/pencil.dart`, `app/assets/reader/pencil.js`). Fixed-layout books and comics still
  turn their pages. The touches have widget tests and the page's script ran in Chromium
  (`web/e2e/app-pencil.mjs`). It wasn't tried with a real pencil, so this stays open until it has been
  tried on an iPad.

**B7.6 — Desktop quotes and notes sync (P1, M)** · New
Desktop quotes, and notes on PDF and comic pages, stay on one computer. Only EPUB notes made
elsewhere sync.
- [x] Quotes and notes on books that also exist on the server sync like the app's highlights. Those
  on local-only books stay local, and each list says which is which.
  *23 December 2026:* they are highlights now, and an older profile's or backup's become highlights
  when it opens (`desktop/QUOTES.md`). A profile made by the version before was upgraded, signed in to
  a temporary server and synced, with EPUB and PDF quotes. On Linux, highlights in an EPUB were drawn
  over the words below them; they are drawn behind their own words now. Windows and macOS weren't tried.

**B7.7 — Look back over your highlights (P2, S)** · New
- [x] A daily handful of past highlights, off by default, opens each one in its book.
  *23 December 2026:* turned on from the Notes page, on each device. The library's home page then shows five
  highlights from before today, the same five on the web, the desktop and the app (cases in `design/notes.json`).
- [x] Share a quote as text or as a picture with the title and author.
  *23 December 2026:* from the Notes page and from a book's own notes. The desktop saves the picture and copies
  the text; its save window and the app's share sheet still need a try on real devices.

**B7.8 — Handwriting (P2, S)** · was TAB-18
- [ ] Writing with a pencil or stylus works in every text field.

**B7.9 — Notes on comic pages (P2, S)** · was desktop ANN-1
The desktop has these.
- [x] A comic page takes a note in the app and on the web too, listed and exported with the others.
  *23 December 2026:* **Notes** in every reader lists the book's page notes beside its highlights and
  exports both, and so does the Notes page.

**B7.10 — The notes screens, designed (P2, S)** · was S5.3.1, S5.7.1
- [x] Add frames for the notes list and the phone layouts to the design, and match them.
  *23 December 2026:* options 3a and 3b in `design/paper-handoff`. The web and the app show a bar in each
  highlight's colour, chapters as headings, and the paper's own fields; on a phone the app's title no longer breaks.

---

## Epic 8 — Reading comics and manga

**B8.1 — Fit and zoom in the app (P0, M)** · was R5.1, TAB-13, SRV-16
The web and desktop have whole page, fit width, fit height and original size, remembered per comic.
The app fits the screen, with pinch and double-tap.
- [x] The app has the same fits. **Fit width** scrolls down a page, then turns.
- [x] While zoomed, a swipe pans and only a swipe at the edge turns. The next page starts at the
  top corner where reading begins. Zoom covers both pages of a spread.
  *21 December 2026:* the app's Page fit setting (whole page, fit width, fit height, original
  size) is kept per comic. A tap moves through a page larger than the screen across, then
  down, in reading order, and turns at its end; a page read backwards into opens at its foot.
  `comic_fit_test.dart` covers fit width, a right-to-left page in fit height, a swipe from the
  middle (pans) and from the edge (turns), and one zoom over both pages of a spread.
- [x] Fit, layout and direction are remembered per series once series exist (B10.1).
  *21 December 2026:* comics already carry their series (from ComicInfo or the file name, in a
  library), so this didn't need to wait for B10.1's series pages. Direction was remembered per series
  by B8.5; now layout and fit are too. A volume with no view of its own opens as the series was
  last read, on the web, the desktop and the app (`comicView.test.ts`, `comic_details_test.dart`).

**B8.2 — Webtoons (P1, M)** · was R5.6, SA-6, TAB-15, MINI-18
- [x] A comic whose pages are mostly more than three times taller than wide opens in vertical
  scroll, with no gaps, on every client.
- [x] The strip can take 60%, 75% or all of the width. In landscape on a tablet it starts at 75%.
  *21 December 2026:* `isWebtoon` and `stripWidth` run the shared cases in
  [design/spreads.json](design/spreads.json) on the web and in the app; Auto scrolls a webtoon,
  and the strip width is kept per comic (on the desktop with the comic's view). In a browser a
  five-page strip opened in scroll with no gap between pages, 75% wide in a landscape window,
  60% once chosen and after a reload, and all the width in portrait. The app's
  `comic_spreads_test.dart` checks the same on a phone and a tablet held sideways.
- [ ] On an iPad mini in portrait, check whether the screen's scroll tilt should change the default.
  It's in [the release checks](docs/release-checks.md#and-on-each-kind).

**B8.3 — Every page at a glance in the app (P1, M)** · was TAB-14, SRV-16
- [x] A thumbnail grid for comics and PDFs marks the current page and bookmarks, and loads as it
  scrolls. Fixed-layout EPUBs join if Readium can draw their pages.
  *21 December 2026:* **Pages** in the app's reader opens the grid at the page being read
  (`page_grid_test.dart`). Comics use 160 px pictures from the server when streaming, else the
  page decoded small; PDFs use pages the server now draws (`GET /api/books/{id}/pages/{n}?w=`,
  `TestRenderPage`, `TestPDFBooks`), so a downloaded PDF read offline shows page numbers.
  Fixed-layout EPUBs aren't in it: flutter_readium gives the app no pictures of their pages.

**B8.4 — No waiting on a page turn (P0, M)** · was V1.3, SRV-16
The server reopens the archive for each page. The web doesn't fetch AVIF pages ahead.
- [x] The server keeps recent archives open. Page times for a 500 MB comic are measured before and
  after.
  *21 December 2026:* `comics.Archives` keeps eight archives open, with a cursor and cache for
  solid RARs. A 500 MB solid CBR turned a page in 3.93 s before and 37.5 ms after (median); ten
  turns took 38.7 s before and 3.9 s after; a 500 MB CBZ went from about 2 ms to 1.5 ms
  (`TestPageTimes`, set `MONTERREY_BENCH_COMICS`).
- [x] The next three pages are ready on every client, AVIF included.
  *21 December 2026:* the server makes pages n+1 to n+3 at the width asked for after each page it
  sends (`TestResizedPagesAreCached`). The web fetches resized AVIF ahead (sent as JPEG); the app
  decodes the next three pages, four when streaming.
- [x] Paging through 300 pages keeps the browser's memory flat.
  *21 December 2026:* In headless Chromium, 900 turns through a 300-page comic of 1200×1800 JPEGs
  (to the end, back to the start, and to the end again): one `<img>` on screen throughout, the
  JS heap 2–4 MB, about 85 DOM nodes, and the browser's resident memory levelling off at about
  500 MB, which is Chromium's own image cache, not growing with the pages read.

**B8.5 — The right direction without asking (P1, S)** · was R5.3
Direction comes from ComicInfo, a Manga library, or your choice for that book.
- [x] A choice on a series covers its other volumes. A Japanese book without other clues reads
  right to left.
  *21 December 2026:* the server reads `<Manga>` and the language (`TestComicDirectionAndFolderChapters`);
  the web (`comicView.test.ts`) and app (`comic_details_test.dart`) keep a series' direction on
  the device.

**B8.6 — CB7, CBT and folders of images (P1, M)** · was V1.4, R5.4
- [x] The server lists them, makes covers and streams their pages, so the web and app read them.
  Downloads arrive as CBZ, as CBR does now.
  *21 December 2026:* `TestComicContainers` scans a CB7, a CBT and a folder of images in a Comics
  library (a Books library leaves folders alone); `TestCB7Comic` reads one through the API and
  downloads it as CB7 and as CBZ. Checked in the web reader in a browser. Formats are `cb7`, `cbt`
  and `images`, as the desktop names them.
- [x] Multi-part and password-protected archives say what's wrong.
  *21 December 2026:* `TestPasswordsAndSplitArchives` covers CBZ, CBR and CB7 behind a password
  (header encrypted too) and a split CBR; later parts aren't listed, and the scan error says
  what to do.

**B8.7 — Backgrounds and borders (P1, S)** · was R5.5, SA-6
- [x] The background can be black, white, paper, or matched to the page's edge.
- [x] Trimming white or black borders is optional, per comic, and never changes the file.
  *21 December 2026:* web, desktop and app read the edge and border from a 160 px copy of each
  page, with the same rules (`comicEdges.test.ts`, `comic_edges_test.dart`); the desktop keeps
  both with the comic's view (`comic_stories.rs`). Checked in a browser: a white-bordered page and
  a black-bordered one, trimmed, on their own edge colour, and still so after a reload.

**B8.8 — Fix a spread by hand (P1, S)** · New
Scans with a missing or extra page put every later pair out of step.
- [x] **Shift by one page** re-pairs the spreads from here on, and is remembered.
- [x] On a phone or in portrait, a wide page can be split into two in reading order, or turned
  sideways to fill the screen.
- [x] The cases join [design/spreads.json](design/spreads.json), so every client agrees.
  *21 December 2026:* `comicGroups` with shifts, `shiftAt` and `wideParts` run the same cases on
  the web (`spreads.test.ts`) and in the app (`spreads_test.dart`); the desktop keeps shifts and
  the wide page choice with the comic's view (`comic_stories.rs`). In a browser: a shift on
  pages 2–3 showed 2 alone and paired 3–4, kept after a reload; in a tall window the wide page
  split left then right, back into it showed the right half, and turned sideways it filled the
  window. The app's `comic_spreads_test.dart` covers the same three.

**B8.9 — Bookmark a panel (P1, S)** · was SRV-16
- [x] A bookmark on a comic keeps a small picture of the page. One list shows them for this comic,
  another for all comics.
  *21 December 2026:* In the app, a comic's bookmarks keep a picture of their page, made from the
  page as read (so a downloaded comic has it offline) or fetched once from the server for one made
  on another device. Contents and marks shows it beside each bookmark; **Comic bookmarks**, from
  the Notes page, lists every comic's bookmarks with their pictures (`comic_bookmarks_test.dart`,
  `page_grid_test.dart`). The web and the desktop get it with bookmarks themselves (B4.2).

**B8.10 — Sharper, clearer pages (P2, M)** · New
The desktop can upscale local comics with Waifu2x.
- [x] Brightness, contrast, sharpness and greyscale, per comic, for faded scans and e-ink.
  *21 December 2026:* **Picture** in the comic settings on the web, the desktop and the app,
  kept with the comic's view (the desktop refuses values out of range, `comic_stories.rs`). The
  web uses a CSS filter and an SVG sharpening kernel (`comicView.test.ts`); in a browser the
  chosen look applied, was still set after a reload, and Reset cleared it. The app draws pages
  through the same colour changes and sharpens them off the UI thread with the same kernel
  (`page_look_test.dart`).
- [x] A magnifier follows your finger or pointer without leaving the page's fit.
  *21 December 2026:* On the web and the desktop, **Magnifier** in the comic settings shows a loupe
  2.5 times larger that follows the pointer, or a finger while it's on (`loupe.test.ts`). In a
  browser it showed the page under the pointer, went away off the page, and clicks still turned
  pages. In the app, press and hold, then move: the loupe sits above the finger and goes when it
  lifts, and the page doesn't move (`page_look_test.dart`).

**B8.11 — Panel by panel (P2, L)** · was R5.7, TAB-16
- [x] Spike first: how well are panels found on western comics, manga and the sample library?
  *21 December 2026:* measured. Panels are found by cutting the page along its gutters, across
  and then down, ordered for the comic's direction. The sample library's 23 pages all show whole,
  which is right for flat test pictures with no gutters. The real-comic measurement used 211 pages
  from the owner's own library, read on this machine and kept out of the repository: three western
  comics (a 1962 issue scanned from yellowed newsprint, a 1980s issue with black-edged panels, a
  2015 issue with painted colour) and three manga. The app's finder ran on every page, and 55 of
  them were checked by eye with the panels drawn on:
  - Modern western comics: 19 of 20 right, either split into the right panels in the right order or,
    for covers, splashes and credits pages, shown whole. One pale, snowy page was cut into scraps.
  - Manga: all 15 checked pages of the two modern series were right, in right-to-left order. In the
    older series, art runs across the gutters, so 7 of its 10 checked pages show whole and 3 are
    split into two large parts. Those pages read in the right order, but not panel by panel.
  - The 1962 issue: 3 of 10 right. Three pages are split into larger groups than the real panels, and
    three show whole, because the gutters are stained and only 2 pixels wide in the 480-pixel copy
    used for finding panels. One advertisement was cut into scraps.

  The measurement changed three rules on every client: a gutter is any pale, barely coloured pixel,
  not only white, because old paper is cream; a gutter can be 2 pixels wide; and a gutter must reach
  the edge of the part being cut, so the white inside a framed panel isn't mistaken for one. Two
  shared cases, yellowed newsprint and a framed panel, hold these in
  [design/panels.json](design/panels.json).
  Still wrong: busy pages with no clear gutters, which show whole; and pale pages and advertisements,
  which can be cut into scraps. Panel by panel is off until it is turned on, so these pages only
  affect readers who choose it.
- [x] Each tap moves to the next panel in reading order. A page without clear panels shows whole.
  *21 December 2026:* **Panel by panel** in the comic settings on the web, the desktop and the
  app, kept with the comic's view. On the web a panel is shown cropped to fill the view, and in
  the app the view zooms to it. Both run the shared cases (`panels.test.ts`, `panels_test.dart`).
  In a browser, a page of four panels and one of three were read panel by panel, back as well as
  forward, and the splash page after them showed whole. `comic_panels_test.dart` checks the same in
  the app, including where each panel lands on screen.

**B8.12 — Chapters inside a volume (P2, S)** · New
- [x] Contents lists chapters marked in ComicInfo's pages or by folders inside the archive, so a
  collected volume can be read chapter by chapter.
  *21 December 2026:* `TestComicInfoCreditsAndChapters`, `TestComicContents`; the web's contents
  panel and the app's chapter list jump to them.

**B8.13 — Who made it (P1, S)** · New
- [x] A comic's page shows its writer, artists, publisher, characters, story arc and summary from
  ComicInfo, with links once people and tags have pages (B10.5).
  *21 December 2026:* a "Who made it" section on the web (`credits.test.ts`) and in the app
  (`comic_details_test.dart`). The links came with B10.5 on 22 December 2026.

**B8.14 — More picture formats (P2, S)** · New
- [x] JPEG XL and HEIC pages show on every client, or the page names the format it can't show.
  *21 December 2026:* They keep their place in the comic and are sent as stored
  (`TestUnconvertedPages`), so Safari shows them; everywhere else the page says "This page is
  JPEG XL…" (web `comicView.test.ts`, app `page_grid_test.dart`, desktop `comic_stories.rs`, which
  also names TIFF). Converting them for every reader would need JPEG XL and HEIC decoders on the
  server, a new dependency not taken here.

---

## Epic 9 — Comic collections and free comics

**B9.1 — The Marvel collection, served (P1, S)** · was C1.1, C1.6, C3.2, PAR-1
Multi-folder libraries, CBR, AVIF, dates and decades are built and were surveyed on the real
collection.
- [ ] Deploy to the home server with the collection mounted read-only, and finish the first full scan.
- [ ] Record the scan time and the size of the database and covers in [deploy.md](deploy.md).
- [x] The web's and desktop's decade counts match for the same files.
  *21 December 2026:* six real year folders on either side of each decade's edge (1949, 1950, 1959,
  1960, 1969 and 1970; 1,211 comics) were scanned by both. The desktop had missed 21 that the server
  read. Twenty were ZIPs named `.cbr` or RARs named `.cbz`, so it now goes by what's inside, as the
  server does. One had a page over the desktop's size limit, which now fails alone. After that the
  counts are the same (274, 293, 356 and 286) but for one: an identical file kept under two months'
  names is two comics on the server and one on the desktop. Four files, one of them the oversized
  one, were read from copies rather than in the full scan. The other three have accents in their
  names, which the test program's locale couldn't open. One comic is damaged and neither reads it.
  The server's scan took 2 min 24 s on a busy computer and made an 8 MB database and 146 MB of covers.

**B9.2 — Decades in the app (P1, M)** · was C3.3
- [x] The decade row, year chips, In order and By series work as on the web. The app remembers the
  last decade per library.
  *21 December 2026:* checked on an Android tablet emulator with 9,000 small made-up comics from the
  1990s, and in `decades_test.dart` and `decade_shelf_test.dart`. The last decade came back after the
  app was reinstalled over itself. A background sync used to put a long shelf back to its first page;
  it now keeps the pages already loaded.
- [ ] Scrolling stays smooth through the roughly 9,000 comics of the 1990s. Checked on an iPad.
  *21 December 2026, not finished:* flinging through the same 9,000 on the emulator loaded more as it
  went, took the same time between frames as the ordinary shelf (a middle value of 54 ms against 48)
  and used 201 MB. The emulator draws without a graphics card, on a computer that was busy, so this
  shows only that a decade is no slower. How smooth it is needs a real iPad.

**B9.3 — Decades in search (P2, S)** · was C3.5
- [x] A chip narrows search results to one decade.
  *21 December 2026:* on the web (seen in Chrome) and in the app (`decade_shelf_test.dart`). The
  desktop shares the web's screen and has its own test of the listing.

**B9.4 — Hidden copies on the desktop (P2, S)** · was C2.3
- [x] Two copies of one issue in local folders show once, as on the server.
  *21 December 2026:* `desktop/core/tests/comic_dates.rs`.

**B9.5 — Free comics to keep (P2, M)** · was MNG-2, MNG-3, MNG-4
- [x] The Manga page gains shelves of public-domain and openly licensed comics, only from
  collections checked by hand, with each licence shown. They download into your library.
  *21 December 2026:* the list is [design/free-comics.json](design/free-comics.json): the 39 episodes
  of Pepper&Carrot (CC BY 4.0) and four books of early comics from the Internet Archive, printed
  before 1931. Pages of each were opened and looked at. Collections there and the Digital Comic Museum
  are left out, because nobody can check their rights by hand. Downloading is tested against stand-in
  sites on the server (`manga_test.go`) and the desktop (`free_comics.rs`). Two were also downloaded
  from the real sites through the server and read in Chrome: *Max and Maurice* and the first
  Pepper&Carrot episode. The desktop hasn't downloaded from the real sites. A listed
  PDF gets its year from the list, not the date it was scanned (`TestFreeComicPDFYear`); the desktop
  shows no year for PDFs. A CBZ carries its licence inside; a PDF doesn't. The desktop's page wasn't
  opened in its own window.
- [x] Following one of these series marks new issues.
  *21 December 2026:* `manga_test.go`, `free_comics.rs`, `manga_page_test.dart`. Following on the web
  showed in the app.

**B9.6 — The Manga page on the web and app (P2, M)** · was MNG-5
- [x] The server serves the curated list. Downloads go into Uploads.
  *21 December 2026:* the page was seen in Chrome at desktop and phone widths, and in the app on the
  Android emulator at tablet and phone sizes. On a phone it opens from Settings. The app compiles for
  the iPad, where the page and its links weren't opened. Only this page makes the server contact other
  sites ([deploy.md](deploy.md#free-comics-and-manga)). An admin downloads for everyone.

**B9.7 — Ask the publishers (P2, S)** · was MNG-1
- [ ] Ask VIZ and Shueisha whether a free reader may list or link to their free chapters. Until one
  says yes in writing, they stay links. Comikey's terms still need checking.
  *21 December 2026, not sent:* drafts are in
  [docs/letters/free-manga-links.md](docs/letters/free-manga-links.md). All three publishers' terms
  were read. VIZ welcomes plain links, MANGA Plus expects them, and Comikey forbids crawling and says
  nothing about links. The table is in [desktop/README.md](desktop/README.md#manga-and-comics).

---

## Epic 10 — A library in order

**B10.1 — Series (P0, L)** · was F2.1, SRV-7, SRV-8, SA-2
Today a series is a name and a number on each book.
- [x] **A record for each series:** its books, cover, description, direction and your progress.
  *22 December 2026:* migration 0020 and `GET /api/series` (`TestSeries`, `TestSeriesIsPrivateToItsLibrary`).
- [x] **Grouping rules with tests:** EPUB collections and Calibre series; ComicInfo, then names;
  volumes and chapters such as `v01`, `c012` and `Vol. 3 Ch. 14.5`. The library's kind picks the
  rules.
  *22 December 2026:* [design/series-names.json](design/series-names.json) is one list of names and answers
  that the server and desktop both test against. Run over the names of the 13,196 files in
  the real comics folder, they made 1,723 series. That showed collected editions named
  `Name v02 - Subtitle` in none, which now join theirs. B9.1's first full scan is still to come.
- [x] **A series page on every client:** Continue, volumes and issues in order with specials apart,
  Mark all as read, and Download.
  *22 December 2026:* seen in Chrome, through the desktop's own server in Chrome, and in the app on the
  Android emulator at tablet and phone sizes. The browser has no Download; it keeps single books
  (B12.1).
- [x] **The grid can show series instead of books,** per library.
  *22 December 2026:* on for comic and manga libraries and off for books. Comics in no series would have
  vanished from this view, so a line under it counts them and lists them.
- [x] One API serves the web, app, desktop and OPDS. The desktop answers it for local books too.
  *22 December 2026:* `desktop/core/tests/library_in_order.rs` and `opds_test.go`. With 3,494 comics the
  desktop answered in 23–158 ms.

**B10.2 — What to read next (P0, S)** · was C3.4, PR-19, SRV-7, SRV-16, SA-2, F2.1 · after B10.1
- [x] The end of a book or issue offers the next one in the order you opened it from: its series, a
  decade, or a reading list. It opens without going back to the library.
  *22 December 2026:* all three clients. In the emulator, reading an issue to its end marked it finished
  and opened the next, also with no network when the next was downloaded; the last book of a list
  offers nothing. Decades are covered by `TestNextInADecade`.
- [x] In the app, it downloads the next one when on Wi-Fi.
  *22 December 2026:* it starts three quarters of the way through a book. With Wi-Fi off the next issue
  waited, and it downloaded when Wi-Fi came back. A switch in Settings turns this off.

**B10.3 — A home page worth opening (P1, S)** · was F3.2, SRV-12 · after B10.1
- [x] Shelves for Continue reading, On deck, Recently added, Recently updated series, Want to read
  and pinned filters.
  *22 December 2026:* web, desktop and app (`TestOnDeckAndNew`, `library_in_order_test.dart`).
- [x] You can reorder and hide shelves, and the order syncs.
  *22 December 2026:* the order is one synced setting for all clients.

**B10.4 — Edit a book's details (P1, M)** · was F2.2, SRV-9
The desktop can do this for local books.
- [x] Admins edit the title, series, people, description, genres, tags, publisher, date, language,
  age rating and cover, for one book, a selection or a series.
  *22 December 2026:* in the browser (`TestEditSeries`, `details.test.ts`). The app has no editing. The
  desktop edits local books as before, one at a time.
- [x] An edited field is locked against rescans until it's unlocked. Files are never changed.
  *22 December 2026:* `TestEditedDetailsSurviveScans`.
- [x] A comic's cover can be any of its pages.
  *22 December 2026:* in the browser, or a picture of your own (`TestCovers`).

**B10.5 — Browse and filter (P1, M)** · was F2.4, SRV-10
- [x] Pages for each author, artist, genre, tag and publisher, linked from every book.
  *22 December 2026:* web, desktop and app. A comic's credits link to them too (B8.13).
- [x] Filters combine: library, kind, format, status, people, tag, year, language, length and
  rating.
  *22 December 2026:* the three clients share the server's rules (`TestBrowseAndFilters`,
  `filters.test.ts`, `library_in_order.rs`). Offline, the app filters what is downloaded.
- [x] A filter can be saved, pinned to the home page, and synced.
  *22 December 2026:* a filter saved in the browser showed on the app's home page.
- [x] A search lists books whose title, author or series matches before those with the words only in
  their text.
  *24 December 2026:* the server does it for every client, on every page and in every sort
  (`TestSearchPutsMatchingTitlesFirst`). A common word used to bury the book it names.

**B10.6 — Reading lists (P1, M)** · was F2.5, SRV-11
- [x] An ordered list mixes books and issues from any series. Keep it private, or have an admin
  share it.
  *22 December 2026:* web, desktop and app (`TestReadingLists`). A desktop list of local books stays on
  that computer.
- [x] Import CBL files. Entries that don't match are listed so you can fix them.
  *22 December 2026:* on the web and desktop. The app shows imported lists but can't import one.
- [x] Continue opens the next unread entry. The app can download the whole list.

**B10.7 — Collections you can manage (P1, S)** · was S5.5.1, SRV-9 · not yet checked against the code
- [x] Rename, delete and reorder collections on every client.
  *22 December 2026:* `TestCollectionsManaged`. In the app this was tested in code but not tried by hand.
- [x] Select several books on the shelf to add them to a collection, mark them or download them.
  *22 December 2026:* web, desktop and app. The browser has no Download.

**B10.8 — Ratings and a reading diary (P1, S)** · New
- [x] Rate a book and write a private review.
  *22 December 2026:* web, desktop and app. A rating given with no network reached the server after
  reconnecting. That can take up to five minutes, or until the app is next opened.
- [x] Each reading keeps its start and finish dates, so a reread doesn't erase the first one.
  *22 December 2026:* `TestDiaryAndStopped`, `TestDiaryFromAnotherDevice`. Dates can be corrected.
- [x] A **Stopped reading** status takes a book off Continue without calling it finished.
  *22 December 2026:* web, desktop and app.

**B10.9 — Reading statistics and goals (P2, M)** · was F6.3, SRV-26, SA-3, S5.4.2
- [x] Time and pages per day and year, books finished, streaks and favourite authors. Private to
  each reader, with CSV export.
  *22 December 2026:* web, desktop and app (`TestStats`, and
  [design/reading-session.json](design/reading-session.json), which all three clients test). Time
  counts only from this version on; books finished before it have dates but no time.
- [x] A yearly goal is optional and never nags. Admins see totals only.

**B10.10 — Details from online sources (P2, L)** · was F2.3, SRV-13, desktop META-1
- [x] Open Library for books and AniList for manga need no account. ComicVine works with the
  admin's own key.
  *22 December 2026:* built in the browser for server libraries, and tested against stand-ins for the
  three sites (`TestSources`). Nothing has been looked up on the real sites. The desktop and
  app don't have it.
- [x] Nothing is sent until a source is turned on, and its page says what it receives.
  *22 December 2026:* all three are off until an admin turns them on.
- [x] Every match is reviewed before it's applied. Locked fields stay as they are.
  *22 December 2026:* in Chrome, with a made-up match, only the ticked field was saved.

**B10.11 — Duplicates and gaps (P2, S)** · was F2.6 · partly new
- [x] Admin lists likely duplicates, and you choose which copy shows.
  *22 December 2026:* in the browser (`TestDuplicates`). It has only seen made-up duplicates, not the
  real collection.
- [x] *New:* a series page shows missing numbers, such as "You have 1–12 and 14".
  *22 December 2026:* web, desktop and app.

**B10.12 — Remove a book in the browser (P1, S)** · New
Uploaded books can only be deleted on the server's disk.
- [x] An admin can delete an uploaded book, after a question that names it, or replace its file and
  keep everyone's place and notes.
  *22 December 2026:* in the browser (`TestDeleteReplaceAndHide`).
- [x] Books in read-only folders can be hidden instead.
  *22 December 2026:* hidden books are listed in Admin, where they can be shown again.

**B10.13 — Views that suit the library (P2, S)** · New
- [x] Choose covers, covers with titles, or a compact list, per library. The choice is remembered.
  *22 December 2026:* web, desktop and app. Each device remembers its own choice.

**B10.14 — When something new arrives (P2, S)** · was F3.3
- [x] A new volume in a series you read shows a badge. The admin can also send a webhook or an ntfy
  message.
  *22 December 2026:* the badge was seen in Chrome and in the app when an issue was added. Notices are
  tested against a stand-in (`TestNotices`); none was sent to a real ntfy topic.

---

## Epic 11 — Getting books in

**B11.1 — Uploads that resume (P0, M)** · was V1.5
An upload is one request, so a dropped connection starts over and Cloudflare's 100 MB limit stops
large comics.
- [x] Uploads go in parts, show overall progress, and continue after a dropped connection or a page
  reload. A finished file is checked and published as it is now.
  *22 December 2026:* web and app. In Chromium, a 49 MB comic carried on after a dropped connection
  and, by itself, after a page reload (`TestUploadInParts`). Not checked through a real tunnel.

**B11.2 — Share to Cafe (P1, S)** · was F8.2, PR-20, TAB-20 · after B11.1
- [ ] On iOS and Android, sharing or dropping an EPUB, PDF or comic uploads it and can download it
  at once.
  *22 December 2026:* written, and covered by the app's tests. In an Android 16 emulator without a
  server, a shared EPUB opened. Left: adding shared and dropped books to the library as an admin, on
  an iPhone or iPad and an Android device.
- [ ] A selected quote can be dragged into another app with its title and author.
  *22 December 2026:* written, from the Quotes and Notes lists. Text selected on the page itself can't
  be dragged. Left: dragging one on an iPad and an Android tablet.

**B11.3 — Open a file in the app without a server (P1, L)** · New
The app needs a server before it can show a book. The desktop doesn't.
- [x] **Open with Cafe** works for EPUB, PDF, CBZ and CBR from Files, email and browsers. First run
  offers **Open a book** beside connecting to a server.
  *22 December 2026:* in an Android 16 emulator, an EPUB and a CBR opened from Files, and were on the
  shelf at their places after a restart. In an iPhone simulator, an EPUB handed to Cafe opened. Not
  checked: email and browsers, a real device, and Android 7, for which it only builds.
- [x] These books keep their place, highlights and notes on the device, in their own shelf.
  *22 December 2026:* the app (`device_library_test.dart`). Pages, chapters and word counts match the
  server's for the same books. A CBR is kept as a CBZ. Searching inside a PDF needs a server.
- [x] Signing in later offers to upload them and carries their notes over.
  *22 December 2026:* the app's own code sent two EPUBs, a CBR and a PDF to a temporary server, and the
  place, highlight, bookmark and rating followed. Admins only.

**B11.4 — MOBI, AZW3 and FB2 (P2, M)** · was F1.3, desktop CNV-2
- [x] With Calibre's `ebook-convert` installed, the server and the desktop turn them into EPUB and
  keep the original. Without it, they explain the option. DRM-protected files are refused
  clearly.
  *22 December 2026:* server and desktop, each with a real MOBI, AZW3 and FB2 and Calibre 7.6
  (`TestOlderCalibreMakesEPUB2`, `converted.rs`). Ubuntu 24.04's Calibre can't make an EPUB 3, so it
  makes an EPUB 2 there. The Docker image has no Calibre. Not tried with a DRM-protected book someone
  bought.

**B11.5 — Plain text, Markdown and web pages (P2, M)** · was desktop FMT-1
- [x] `.txt`, `.md` and `.html` files open as books with chapters, a place and the usual type
  settings.
  *22 December 2026:* server and desktop, from the same cases. One of each was uploaded and opened in
  Chromium. The app reads them from a server.

**B11.6 — Move from Calibre (P2, M)** · was F5.4, desktop MIG-1
- [x] A Calibre library's series, tags, ratings and covers come across on the first scan, on the
  server and the desktop.
  *22 December 2026:* server and desktop, from the same cases
  ([design/calibre-metadata.json](design/calibre-metadata.json)), and seen in Chromium. They're read
  from each book's `metadata.opf`. Only made-up libraries were tried, not a real one.

**B11.7 — Move from Kavita (P1, L)** · was SRV-28
- [x] Import readers, progress, Want to Read, collections, lists, ratings and notes, matched by
  file path, from Kavita's API or a copy of its database.
  *22 December 2026:* from a copy of its database, in Admin (`TestMoveFromKavita`). The test's database
  is made up from Kavita's schema. *23 December 2026:* a small real Kavita's was read too.
- [x] A dry run shows what matches before anything is written. Running it twice changes nothing
  more. Readers get invite links, because passwords can't move.
  *22 December 2026:* in Chromium, from the dry run to a reader joining by link. A used link is refused.

**B11.8 — Your reading history (P2, S)** · New · after B10.8
- [x] Import and export finished books, ratings and dates as a Goodreads-style CSV.
  *22 December 2026:* web and desktop, under **Your reading** (`history.test.ts`). Tried in Chromium with
  Cafe's own file; a Goodreads file is in the tests. The app has no import or export.

---

## Epic 12 — Offline and on other devices

**B12.1 — Install the web app and read offline (P1, L)** · was F8.1, SRV-20
- [ ] Cafe installs from Chrome, Edge and Safari with its own icon.
  *23 December 2026:* Chromium reports nothing in the way of installing it. Left: installing it from
  Chrome, Edge and Safari on a real computer, iPad and phone, over https.
- [x] **Keep for offline** stores a book in the browser. Your place and notes go to the server when
  you're back, by the app's rules.
  *23 December 2026:* in Chromium with an EPUB, a PDF and a comic, the server gone and back
  (`web/e2e/offline.mjs`). Needs https or localhost. Not seen in Safari or Firefox.
- [x] A list shows offline books and their sizes, with Remove.
  *23 December 2026:* **Offline** in the menu. Removing the last book, or signing out, leaves nothing.

**B12.2 — KOReader (P1, M)** · was F5.2, OPDS-11, SRV-27, SA-5
- [x] E-readers running KOReader save their place to Cafe, and Cafe opens nearby. Books are matched
  by the file's hash.
- [x] The desktop can use any KOReader sync server for local books.
- [x] Start with a manual "use this place", because automatic sync can undo progress.

*Done 23 December 2026:* the cases in `design/koreader.json` hold the server and the desktop to the same
hashes and places. Places go one way, from KOReader to Cafe, except that the desktop can send a local
book's place to its sync server. Tried with a temporary server in Chromium (`web/e2e/koreader.mjs`, which
speaks KOReader's protocol) and in the desktop's window on Linux. Not tried with KOReader itself on an
e-reader, or in the app on a device.

**B12.3 — Kindle and Kobo (P2, M)** · was F5.3, SRV-27
- [x] Send a book to a Kindle by email through the admin's own mail server.
  *23 December 2026:* **Send to Kindle** on a book's page on the web, the desktop and in the app's
  book menu; the mail server is set under Admin. EPUB and PDF up to 50 MB, only to `@kindle.com`
  addresses. Tried in Chromium with a test mail server. Not tried with a real provider or a Kindle.
- [x] Decide on Kobo after seeing how Kavita's sync works in practice.
  *23 December 2026:* looked at Kavita 0.9.2 and Komga. Both stand in for Kobo's own store: you edit
  `api_endpoint` in a hidden file on the e-reader, the key to your account is in that address, and
  EPUBs pass through another program (kepubify) to keep your place. Komga's guide says a normal EPUB's
  place is only kept by chapter, and Kavita's 0.9.2 notes tell of large comics failing to download.
  Left out for now: KOReader runs on a Kobo and works with Cafe's catalog and place sync (B12.2).
  Claude's pick, easy to change: pick it up again if someone wants Kobo's own reader to sync.

**B12.4 — Books that download themselves (P1, S)** · New
The app can download the next three in a series when asked.
- [x] **Keep the next few ready** downloads unread volumes of a series, list or shelf on Wi-Fi as
  you finish others, within the storage limit.
  *23 December 2026:* in the app, on a series, a reading list, a collection and an opened shelf, three
  books each (`keep_ready_test.dart`). A book removed by hand stays off the device. Not tried on a phone
  or tablet yet.

**B12.5 — More than one server (P2, M)** · was F8.3
- [x] The app and desktop sign in to several servers. Each keeps its own downloads and unsent
  changes.
  *23 December 2026:* **Other servers** on the desktop's Server page, and **Servers** in the app's
  Settings and on its sign-in screen. One library shows at a time. Changes for the others are sent when
  they can be reached, without switching. Tried in the desktop's window with two servers
  (`several_servers` in `server_sync.rs`); in the app with two test servers
  (`several_servers_test.dart`), not on a device.

**B12.6 — Your devices, in the app (P2, S)** · was PAR-2, PR-3
- [x] The app lists signed-in devices and can sign one out. The web can rename them.
  *23 December 2026:* **Your devices** in the app's Settings lists, renames and signs out
  (`devices_page_test.dart`); the web and the desktop rename too. Tried in Chromium and through the
  desktop's own server. A name now survives a password change. Not tried in the app on a device.

**B12.7 — E-ink and home screens (P2, M)** · was F8.4
- [x] An e-ink mode has no animation, pure black on white, and a full refresh every few turns.
  *23 December 2026:* **E-ink screen** in the app's Settings, the web's Account and the desktop's
  Appearance, kept on that device, with a choice of how often the whole screen is redrawn.
  Tried in Chromium; the app only by its tests (`e_ink_test.dart`). Not tried on an e-ink device.
- [ ] A Continue reading widget on iOS and Android.
  *23 December 2026:* written for both (`ContinueWidget.kt`, `app/ios/ContinueWidget`), with the
  app's side tested (`home_widget_test.dart`). Left: seeing it on a real phone and tablet, and
  signing the iOS app with its new app group.

**B12.8 — Reading trackers (P2, M)** · New
- [x] Finished volumes can be sent to AniList or another tracker, per reader, off by default. It
  says what it sends.
  *23 December 2026:* AniList. An admin enters a client's ID, a reader connects their account under
  Account on the web, and picks series on their pages (web, desktop, app). The server sends the last
  finished volume and chapter, and never lowers a number. Tried in Chromium against a stand-in for
  AniList. Not tried with the real AniList, which needs a client of Sanjee's.

---

## Epic 13 — Catalogs and other servers

**B13.1 — Addresses that are secrets (P0, S)** · was OPDS-4
Kavita puts each reader's key in the address, and the desktop saves addresses in a plain file.
- [x] The desktop keeps the address in the keychain, and only the host in its files, lists, logs
  and backups.
- [x] A new key keeps the catalog, its name and its downloads.

*Done 23 December 2026:* desktop. Links in saved pages keep their path, with a stand-in for the key.
Addresses with nothing secret in them, such as Project Gutenberg's, stay in the profile. Checked in
the Linux app with GNOME Keyring and a real Kavita, searching the profile, cache and WebKit's data
for the key, and after a restart. Not checked: the keychains of macOS and Windows. Without a
keychain, an address saved by an earlier version stays where it was.

**B13.2 — Cafe's catalog in real reading apps (P1, M)** · was OPDS-10
- [ ] Sign in, browse, search, download and stream from KOReader, Panels, Chunky, Moon+ Reader,
  Librera and Thorium. Results go in the README.
- [x] Both feed versions pass an OPDS validator. *23 December 2026:* every page of a small test
  library, against the published 1.2 and 2.0 schemas (`tools/opds-check.py`). Thorium's own parser
  (`r2-opds-js`) reads both too. The apps themselves haven't been tried.
- [x] The desktop suggests the catalog of the server it's signed in to. *23 December 2026:* tried in
  the Linux window, up to reading a comic from it.

**B13.3 — Catalogs in the app (P1, L)** · was OPDS-5
- [x] Decide first whether the app reads feeds itself or the server does it (B13.9). The server.
- [x] Add, browse, search and download from a catalog as on the desktop. Passwords stay on the
  server, so the device has none to store.

*Done 23 December 2026:* under **More → Catalogs from other servers**. A book is added to the
library, or kept on the device only. The app's own code was run against a temporary server with real
Kavita, Komga and Calibre catalogs. Not checked: the page on a phone or tablet. It has no "shelves
you open most".

**B13.4 — Read a catalog's comic without downloading it (P1, L)** · was OPDS-6, SA-1
- [x] A streamed comic opens at once on the desktop, then in the app, with spreads, direction and
  zoom. **Download to keep** carries your place over.

*Done 23 December 2026:* for catalogs with OPDS page streaming: Kavita, and Komga's OPDS 1.2 feed. It
opens at the page you'd reached there. Your place stays on the device until you keep the comic, and
Kavita is asked not to move its own (B13.8). Tried in the Linux app with both, comics and a PDF; the
app's code was run against a temporary server with Kavita. Not checked: a phone or tablet, or a slow
connection. The web still downloads first, and Komga's OPDS 2.0 pages aren't used.

**B13.5 — Checked with Kavita, Komga and Calibre (P1, M)** · was KAV-3, OPDS-1, OPDS-2 · after B13.1
- [x] Browse, search, download and read from each on the desktop. Their feeds become test files with
  the keys replaced. The README has a short table of what works.
- [x] Kavita's progress marks show as progress, not as signs in titles.

*Done 23 December 2026:* desktop, with Kavita 0.9.2, Komga (its image of 23 November 2026) and
Calibre 7.6 in temporary containers, on the generated sample library. The feeds are in
[design/opds](design/opds/) and the table is in
[desktop/README.md](desktop/README.md#catalogs-from-other-servers). Not checked: large libraries.

**B13.6 — More ways to sign in to a catalog (P1, S)** · was OPDS-3
- [x] Digest (Calibre's default), bearer tokens and OPDS Authentication 1.0. A refused sign-in asks
  again without losing your place.

*Done 23 December 2026:* desktop. Digest was checked with Calibre and the sign-in document with
Komga. Tokens and OAuth passwords were checked only against test servers. Signing in on a
catalog's web page (OAuth's implicit grant) isn't supported.

**B13.7 — Kavita beside Cafe (P2, M)** · was KAV-1, KAV-2, KAV-4
Lowered from P0: Cafe now aims to make Kavita unnecessary. It's still needed for B14.8's comparison
and for B13.5.
- [x] An optional Compose profile runs a pinned Kavita on the same folders, read-only, with its
  settings backed up. The deploy guide covers https, updates and keys.
- [x] A report lists files the two servers would group differently. It renames nothing.

*Done 23 December 2026:* Kavita 0.9.2, `COMPOSE_PROFILES=kavita`. Its start as an ordinary user, and
restoring its own daily backup, were tried here. The report is in **Admin → Move from Kavita**, from a
copy of Kavita's database. Not checked: a Raspberry Pi, a proxy with https, and a real library.

**B13.8 — Your place in Kavita (P2, L)** · was OPDS-8 · after B13.5
- [x] Send or take your place by hand first.
- [ ] Automatic sync waits until a month of real use shows it right.

*23 December 2026:* by hand, on the desktop, from a book's page, and from the reader for a comic read
without downloading it. Tried in the Linux app with a real Kavita: a comic sent, an EPUB taken. It
isn't on the web or in the app: their catalogs use the admin's key, so everyone's places would land
in one Kavita account.

**B13.9 — Outside catalogs through the server (P2, M)** · was OPDS-9
- [x] An admin adds a catalog once. Readers browse it on the web and in the app and never see its
  key.

*Done 23 December 2026:* links reach readers sealed, and stop working when the address changes.
The parser is a second copy of the desktop's, in Go, and both run the cases in
[design/opds](design/opds/). Checked in Chromium with real Kavita, Komga and Calibre, looking for the
keys in everything the browser received and in the server's log. Not checked: Safari and Firefox,
and tokens or OAuth with a real catalog.

**B13.10 — Richer feeds (P2, M)** · was OPDS-7, OPDS-12, OPDS-11
- [x] **Reading other catalogs:** filters, grouped shelves and pinned shelves. *Done 23 December 2026:*
  the shelves you open most come first, on the web and the desktop. Checked with Komga's groups.
  Filters were checked only with feeds written by hand.
- [x] **Cafe's own feed:** Want to read, Finished and reading lists, small covers in lists, optional
  progress marks, and a proper sign-in document. *Done 23 December 2026:* small covers show on
  series and reading lists, in 1.2 (2.0 has no place for them). Marks are `?marks=1`.

---

## Epic 14 — Running the server

**B14.1 — Run it without a terminal (P1, M)** · was V1.9, SRV-6, F7.3, F7.2, S6.5.1
Admin shows the version, disks, backups, warnings and unreadable files.
- [x] A Tasks page shows each scan, backup, cover rebuild, index rebuild and cache clean-up: last
  run, how long it took, next run, and Start. Each library has its own scan interval.
- [x] `/readyz` fails when the database or disk can't be used.
- [x] The last 1,000 log lines can be read and downloaded with secrets removed. Unreadable files
  have Try again.
- [x] Library, reader and device totals show in Admin. `/metrics` is optional.

*Done 23 December 2026:* server and web; the app and desktop have no Admin. `/metrics` needs
`MONTERREY_METRICS_TOKEN`. Checked in Chromium on a temporary server with the generated fixtures.
Not checked: how long rebuilding covers or the search index takes in a big library.

**B14.2 — Invites, roles and age ratings (P1, M)** · was V1.8, SRV-24, F4.3, PAR-2
- [x] An invite link expires, sets the libraries, and works in the web, app and desktop.
  *23 December 2026:* **Admin → Readers → Invite someone** makes a link for 1 to 90 days that adds
  one reader, who chooses their name and password. The app and desktop take the pasted link.
- [x] Permissions to download, upload and edit details are separate from Admin.
  *23 December 2026:* PDFs are still sent to the browser without the download permission, because it
  draws them from the file. The app reads EPUBs and PDFs from a copy, so there it opens only comics.
- [x] A reader can be limited to an age rating. The admin chooses what happens to unrated books.
  *23 December 2026:* ratings are read as an age, from ComicInfo or what an admin typed. Readers moved
  from Kavita keep their limit.

**B14.3 — Two-factor and single sign-on (P1, M)** · was F4.1, F4.2, SRV-25, PAR-2
- [x] Password accounts can add a code from an authenticator app, with recovery codes.
  *23 December 2026:* set up on the web, and asked for in the web, app and desktop. An admin can turn
  it off for someone who lost their phone. OPDS needs a catalog token then.
- [ ] OpenID Connect works with Authentik, Authelia, Keycloak and Pocket ID, in the web, app and
  desktop through the system browser.
  *23 December 2026:* works with Authelia 4.39 and Keycloak: web in Chromium, the desktop in its
  window on Linux, and the app's own code with a browser beside it. Not tried: Authentik, Pocket ID
  (their images can't be downloaded in cloud threads), and the app on a device.

**B14.4 — Security review (P0, S)** · was F7.4
Raised from P1, because the server is already on the internet and the image is about to be public.
- [x] Add a content security policy that still lets EPUBs draw, and block scripts in books.
- [x] Check cookies, upload limits (zip bombs, paths that escape), image sizes, rate limits beyond
  sign-in, and the code under `register`. Fix what's found, with a test for each.

*Done 23 December 2026:* server and web. Limits are listed in [deploy.md](deploy.md#security-limits).
Checked in Chromium on the generated fixtures: 16 books in EPUB (flowing, fixed-layout,
right-to-left), PDF and comic formats, with a highlight, and a scripted book
(`web/e2e/book-policy.mjs`). Not checked: Safari, Firefox, the packaged desktop app, and Go modules
against the vulnerability database, which cloud threads can't reach. npm's audit found nothing.

**B14.5 — Tokens for scripts (P2, S)** · was F4.4
- [x] Named, revocable API tokens, read-only or read-write (2026-12-23), under **Tokens for scripts**
  on the Account and Admin pages.

**B14.6 — Small machines and NAS boxes (P1, M)** · was SRV-4
- [ ] Memory and first-page time on a 2 GB Raspberry Pi 4 and a NAS with 10,000 comics, with a
  written budget and the needs stated in the README.
  - 2026-12-23: the budget is in `deploy.md` and the needs are in the README. They come from a
    container held to 2 GB and 1.3 cores, with 10,000 made-up comics. Resizing pages and covers
    became about five times faster. Still to do: the same on a real Raspberry Pi 4 and a NAS.
- [ ] Tested templates for Unraid, TrueNAS and Synology.
  - 2026-12-23: the templates are in `docker/`. Each was started with its own user, folders and
    options on a Linux machine. Still to do: trying them on the real systems.

**B14.7 — Books in a bucket (P2, L)** · was F7.1, R10.1
- [ ] Follow [ADR 0006](docs/adr/0006-s3-storage.md). Parked unless the VPS becomes the main server.

**B14.8 — Measured beside Kavita (P1, S)** · was SRV-29, SRV-30 · after B13.7
- [x] Scan times, memory, library load, book open and page turns on the same folders, in
  `docs/kavita-comparison.md` and repeated each release.
- [x] The README says who should pick which.

*Done 24 December 2026:* `tools/kavita-comparison` measures both on 2,000 made-up books, in containers
held to 2 GB and 2 cores. Cafe is ahead in memory and in the browser; Kavita scans EPUBs in half the
time and uses half the disk. It showed that the web reader waited 0.6 s for nothing each time a book
opened, which is fixed. Not measured: a real library, a Raspberry Pi or NAS, Safari and Firefox.

**B14.9 — Languages (P2, M)** · was F8.5, SRV-23
- [ ] Text moves into translation files for the web, app and desktop menus, with plurals and dates.
  Start with the languages people ask for.

**B14.10 — Private shelves (P2, S)** · New
- [ ] The app can ask for Face ID, a fingerprint or a PIN to open.
  - 2026-12-23: built, under **Settings → Privacy**, with the device's own passcode as the PIN. Still
    to do: trying it on a real iPhone or iPad and an Android device.
- [x] A reader can hide books or a library from home, search and history until unlocked (2026-12-23),
  with a PIN that works on the web, the desktop and the app. Script tokens and OPDS never list them.

**B14.11 — Libraries set up like Kavita's (P1, M)** · New
- [x] An admin adds as many libraries as they like, each with a name, a kind and one or more
  folders, in a dialog with General, Folders and Advanced tabs. **Edit** changes any of it later.
- [x] Adding or removing a folder keeps every book's id and reading history; a removed folder's
  books are missing until it's back.
- [x] Advanced: the formats a library lists, exclude patterns for files and folders, folder
  watching, and whether it shows on Home and in searches of every library.
- [x] The web Library page has a picker to browse one library or all of them.
- [x] The app lists the libraries and browses one at a time: a menu on the Library title,
  remembered per account and kept for offline use.
- [x] A library's own scan interval (B14.1).
- [x] A library's own cover (2026-12-23), chosen in its dialog and shown where readers pick a library on
  the web and in the app.

---

## Epic 15 — Accessible, and read aloud

**B15.1 — Screen readers in the app (P0, M)** · was R7.1, A1.7, S5.7.2
- [ ] With VoiceOver and TalkBack, find, open and read a book from page to page without help. Every
  control says its name and value. Record the walk-through.

  24 December 2026: tests go through the same screens as B15.2 and fail on a control without a name or
  a value, and one turns a book's pages as a screen reader does. The walk-through is written in
  [docs/accessibility.md](docs/accessibility.md). Open: doing it on a real iPhone or iPad with
  VoiceOver and an Android phone with TalkBack.

**B15.2 — Large text and small phones (P0, M)** · was R7.2, A1.7, S5.7.1
- [x] Every screen, the reader included, works on an iPhone SE-size phone and at 200% text with
  nothing cut off.

  24 December 2026: tests lay out 29 screens and sheets, a comic in the reader among them, at
  320 × 568 points, and at 375 × 667 with 200% text, and fail when something overflows or is cut
  off. Not looked at on a real small phone.

**B15.3 — The web for everyone (P1, M)** · was SRV-19
- [x] Everything works by keyboard with visible focus. CI checks the library, reader and panels
  against WCAG 2.2 AA.

  24 December 2026: `make web-accessibility` opens every page, the EPUB, PDF and comic readers and
  their panels in Chromium on a temporary server, checks them with axe in light, dark and on each
  page colour, tabs through them, and looks for anything cut off at 320 pixels. It found and this
  fixed: page turns within a numbered page that weren't announced, focus lost when a panel closed,
  controls too faint on Dusk pages, and comic picture settings cut off at the side. A book's own
  text isn't checked, because it's the publisher's.
- [ ] VoiceOver on iPad Safari and NVDA on Firefox read a book and announce page turns.

**B15.4 — Screen readers on the desktop (P1, S)** · was desktop A11Y-1, SD3.3, THM, TXT
Orca passed on Linux.
- [ ] VoiceOver and Narrator pass on the installed app, including Settings, themes and type.
- [x] Orca passes again for the theme and settings work added since.

  24 December 2026: Orca 46 on the Linux window read EPUBs, PDFs and comics, every control in
  Settings, and the themes. What it can't do with WebKitGTK is in
  [docs/accessibility.md](docs/accessibility.md).

**B15.5 — Read aloud (P1, L)** · was F6.1, PAR-6, desktop TTS-1
- [x] Spike first: which voices does each client have, WebKitGTK included?

  24 December 2026: [docs/spikes/read-aloud.md](docs/spikes/read-aloud.md). WebKitGTK has none, so
  the Linux desktop asks the computer's own speech service.
- [ ] The sentence being read is highlighted and pages turn, for EPUBs and text PDFs. Speed, voice
  and a sleep timer work the same on every client.
- [ ] The app keeps reading with the screen locked, with lock-screen and headphone controls.

  24 December 2026: both are built on every client, with shared cases in `design/read-aloud.json`,
  and tried in Chromium and the Linux desktop window. Open: hearing the app on a real iPhone and
  Android phone, locked and with headphones, and the Mac and Windows desktop.
- [x] System voices only, so no text leaves the device.

  24 December 2026: voices that need a network, which some browsers and phones list, are never
  offered or used.

**B15.6 — Books with sound (P2, L)** · New
- [ ] Audio and video inside an EPUB play in place on every client.
- [ ] EPUBs with recorded narration highlight the text as it plays.

  24 December 2026: both are built on every client, with shared cases in `design/narration.json`,
  and tried in Chromium and the Linux desktop window. Open: trying them in the app on a real iPhone
  and Android phone, in Safari, and in the Mac and Windows desktop.

---

## Epic 16 — Fast and light

Targets are for release builds. The iPad mini 6 is the reference tablet: 4 GB of memory, 60 Hz.

**B16.1 — Numbers from real devices (P0, S)** · was MINI-1, MINI-2, TAB-23, R8.1
- [x] Steps to profile on the mini are in [deploy.md](deploy.md#measuring-speed-on-a-device).
  *23 December 2026:* they use the app's own log (B16.2). Not followed on a device yet.
- [ ] `docs/perf-mini.md` records cold start, library scrolling, opening a book, page turns, setting
  changes, memory after 30 minutes and battery after an hour. It uses the same named books each
  time, including a long novel, a 500-page scan and a 300-page comic.
- [ ] The same for one mid-range Android phone.

**B16.2 — Frame times from the app itself (P1, S)** · was MINI-3
- [x] A hidden switch logs frame times and heat per screen to a file you can share.
  *23 December 2026:* hold **About Cafe** in Settings. The file also has the app's memory. A test covers
  the file; sharing it and the heat haven't been tried on a device.

**B16.3 — The library shows at once (P0, S)** · was MINI-4
It waits for sync today.
- [ ] The saved shelf shows within 300 ms of closing a book, and updates in place without jumping.
  *23 December 2026:* the library opens on the saved shelf and never waits for sync, and changes take
  their place without a spinner (`library_at_once_test.dart`). Every library, tab,
  opened listing and series is kept on the device, the 40 used last. With 1,250 comics on a test
  server that took 1.5 seconds an answer, a shelf seen before showed in under 0.1 seconds (it took
  1.7). Still to do: the 300 ms on a device.

**B16.4 — Covers at the size shown (P0, S)** · was MINI-5
Covers are decoded at full size in the grid.
- [ ] Covers decode at their size on screen. Scrolling 200 books keeps 95% of frames under 16.7 ms.
  *23 December 2026:* covers decode at the size shown. Still to do: the frames on a device.

**B16.5 — Smooth page turns (P0, M)** · was MINI-7, R8.1, TAB-23, A1.1
- [ ] 95% of frames under 16.7 ms (8.3 ms at 120 Hz) for EPUB, PDF and comics, one and two pages,
  on an iPad and an Android phone. Saving and sending your place never runs during a turn.
  *23 December 2026:* your place is saved once the finger is up and the turn has ended, and comic pages
  decode between turns. Still to do: the frames on both devices.

**B16.6 — Comics within memory (P0, M)** · was MINI-11, MINI-12, R8.3, TAB-23
- [x] Decode the current spread, two pages ahead and one behind, at the width the screen needs.
  *23 December 2026:* `comic_memory_test.dart`.
- [x] A written memory budget per format. A memory warning frees what can be rebuilt, and an app
  closed by the system reopens on the same page.
  *23 December 2026:* the budget is in [docs/app-memory.md](docs/app-memory.md), worked out from the
  code. Tested in the app's tests, not on a device.
- [ ] A 600-page volume keeps memory flat with no blank pages.
  *23 December 2026:* a test turns through 600 pages: no blank ones, and only the pages nearby are kept.
  Still to do: the memory on a device.

**B16.7 — Quick to open (P1, M)** · was MINI-6, MINI-9, MINI-10, R6.1
- [ ] A cold start takes under 1.5 seconds. A long downloaded novel opens in under 1 second, and a
  streamed comic's first page shows in under 1.5 seconds at home.
- [ ] Fast scrolling in a 500-page scan shows a page within 250 ms of stopping.

**B16.8 — Settings feel instant (P1, S)** · was MINI-8, R8.2
- [ ] Size, theme and margin changes show within 150 ms, even in a long novel. Slower ones show
  quiet progress.
  *23 December 2026:* in the app, only the latest of several quick changes to an EPUB is laid out, and
  one that takes over 300 ms shows a thin line at the top. Still to do: the 150 ms on a device.

**B16.9 — Quiet while you read (P1, M)** · was MINI-13, MINI-14, MINI-15, R8.3
Sync asks the server every 30 seconds.
- [ ] Nothing redraws on a still page. Sync checks less often while reading and sends your place
  after a pause in turning.
  *23 December 2026:* with a book open sync asks every 5 minutes, or 15 in Low Power Mode, and your
  place goes 10 seconds after the last turn, or once a minute if you keep turning
  (`quiet_sync_test.dart`). Still to do: seeing on a device that a still page draws no frames.
- [ ] An hour of reading uses no more battery than Apple Books, without heat. Low Power Mode does
  less still.

**B16.10 — Work behind the page (P1, S)** · was MINI-16, MINI-17
- [ ] Page turns stay smooth while a 300 MB comic downloads.
- [ ] With 5,000 notes, a sync change takes under 50 ms and the Notes page opens in under 300 ms.
  *23 December 2026:* a sync change with 5,000 notes takes under 50 ms in a test on a computer. The
  Notes page opens as fast with 5,000 notes as with 100. Still to do: both on a device.

**B16.11 — Big libraries (P0, M)** · was SRV-5, C1.6, desktop LIB-6
- [ ] **50,000 files on a Raspberry Pi 4:** listed within 30 minutes and rescanned within a minute,
  with covers and search filled in behind.
  *23 December 2026:* a scan that finds 100 new files or more lists them first, and fills in covers, page
  sizes and search text after. 50,000 small made-up books on a 4-core cloud machine: listed in
  79 seconds, read whole in 22 minutes, rescanned in 1.3 seconds (`TestPerformanceBig`). Still to
  do: a real Raspberry Pi 4, with real books on its drive.
- [ ] **20,000 books:** the library shows in under a second and scrolls smoothly on the web and app.
  *23 December 2026:* with 20,000 books the web shows its first covers in 0.5 seconds. More come by
  themselves near the end of the shelf, and scrolling through 6,000 made no pause over 100 ms
  (`web/e2e/library-5000.mjs`, Chromium). With 50,000 every list answers within 0.6 seconds.
  Still to do: the app, on a device.
- [x] The desktop moves to SQLite if 5,000 books or page turns miss their limits.
  *23 December 2026:* not needed yet. With 5,000 books and 500 of them begun, a page turn is saved in
  10 ms (limit 20 ms), and filters answer within their 200 ms. Saving was about three times slower
  before. With all 5,000 begun it takes about 45 ms, so a library like that would need the move.
  Measured by `measure_filters_on_five_thousand_books`.

**B16.12 — A quick web app (P1, M)** · was SRV-22
- [x] The library loads under 250 KB of script, checked in CI. Readers load when a book opens.
  *23 December 2026:* 109 KB as the server now sends it, compressed (341 KB unpacked), down from 602 KB.
  Every page but the library is a script of its own. `npm run size` fails over 150 KB.
- [x] The grid draws only the rows on screen.
  *23 December 2026:* the browser skips tiles that are off screen (`content-visibility`), so find in
  page, keyboards and screen readers still reach them. Tried in Chromium only.
- [ ] From a Pi over Wi-Fi, the first page shows in 2 seconds and a book opens in 1.

---

## Epic 17 — The desktop as a home library

**B17.1 — How it starts and what it shows (P1, S)** · was desktop GEN-1
Settings explains startup but doesn't let you choose it.
- [x] Start with the last book, the library or the Gutenberg page. Set the default sort and cover
  size. A missing book falls back to the library.
  *24 December 2026:* under **Library & Startup**. Without a choice it starts as before, with what was
  open last time. The library says which book was missing. Tried in the desktop's window on Linux.

**B17.2 — Input and motion (P1, S)** · was desktop GEN-2
- [x] Choose what the wheel and arrow keys do in paged reading. Reduce motion follows the system or
  stays on.
  *24 December 2026:* the wheel can turn pages either way or not at all; the arrow keys can use left and
  right, all four, always forward for right and down (for right-to-left books), or none. Tried in the
  desktop's window on Linux with a comic.

**B17.3 — Storage in plain view (P1, S)** · was desktop GEN-3
- [x] Settings shows where books, notes and caches live, their sizes and limits, and what backups
  and sync include. Clearing a cache says first what goes.
  *24 December 2026:* under **Storage & Sync**. Only caches can be cleared. On a Mac, the web view keeps
  appearance settings outside this folder, so they aren't counted.

**B17.4 — Settings that hold on every system (P1, S)** · was desktop SET-1, SET-2, SET-3, RDR-3
Built and checked on Linux, apart from what's below.
- [x] Two windows changing different settings keep both changes, and a failed save is shown. Confirm
  with tests that upgrades and resets behave by scope.
  *24 December 2026:* `web/src/settingsScopes.test.ts`, and two real windows on Linux
  (`desktop/tools/two-windows-settings-smoke.js`).
- [ ] On macOS, Windows and Flatpak, check Settings, themes, look-up and saving notes.

**B17.5 — Search inside every local book (P2, L)** · was desktop FTS-1
- [x] An index built in the background, kept on this computer, and easy to delete.
  *24 December 2026:* off until the reader turns it on, from a library search or **Storage & Sync**.
  EPUBs (converted books too) and PDFs with text; scans and comics have no words to find. It's a file
  of its own (`book-text.sqlite3`), and deleting it turns the search off. Pieces of text and places are
  the server's, with shared cases in `design/book-text.json`. In a made-up library of 300 long books, a
  search took under a second. Tried in the desktop's window on Linux with two EPUBs and a PDF.

**B17.6 — Convert and repackage (P2, L)** · was desktop CNV-1, CNV-3
- [x] Save a CBR, CB7, CBT or image folder as CBZ.
  *24 December 2026:* **Save copies…** for the books chosen on a shelf, and **Save a copy…** for one.
  Pages are unchanged and in reading order, with the comic's own ComicInfo. One issue of an archive
  with several becomes a CBZ of its own.
- [x] Convert several DRM-free books with presets, progress and a check of each result.
  *24 December 2026:* in the same panel: EPUB, EPUB for e-ink, AZW3, and A5 PDF, through the reader's own
  Calibre. Each result is opened again: every page of a CBZ, the words of an EPUB. The first three were
  tried with Calibre 7.6; for PDF only Calibre's own command was, as it won't lay out pages for the
  test machine's root user.

**B17.7 — Change the files themselves, if you ask (P2, L)** · was desktop EDT-1, EDT-2
- [x] Write edited details into an EPUB or CBZ, with a backup, keeping your place and notes.
  *24 December 2026:* **Details in the file…** in a local book's actions. The title, authors, series,
  number and tags are written, not the cover. The new file is checked before it replaces the old one,
  and **Put the original back** undoes it. Signed EPUBs, archives of several issues and copies of a
  server's books are left alone.
- [x] Prototype an EPUB editor with preview, validation and undo before committing to one.
  *24 December 2026:* in [spikes/epub-editor](spikes/epub-editor/README.md), which works and advises
  against a full editor for now: Calibre and Sigil have one, and changing text can lose highlights.

**B17.8 — Copy to a device (P2, M)** · was desktop DEV-1, DEV-2
- [x] Copy books to a folder or drive with a naming pattern. Look at MTP afterwards.
  *24 December 2026:* **Save copies…** too. Names suit FAT drives and Windows, nothing there is
  replaced, and copies are read back. Tried in the desktop's window on Linux with a folder; not with a
  real drive or e-reader. MTP looked at, and left out: Linux shows such a device as a folder, which can
  be picked, but macOS and Windows don't, and a library for it would add to a program close to its size
  limit. Most e-readers connect as a drive.

**B17.9 — Scripts and extensions (P2, M)** · was desktop CLI-1, EXT-1
- [x] `--add`, `--list`, `--export-notes` and `--backup` work without a window. Extensions wait until
  those have settled.
  *24 December 2026:* also beside a running app, which shows added books straight away. Tried on Linux
  without a display; not on macOS or Windows.

**B17.10 — Share and list your library (P2, L)** · was desktop CAT-1, SRV-5
- [x] Open a saved filter as its own library and export the list as CSV.
  *24 December 2026:* **Open as library** and **Export this list as CSV…** in the desktop's filters.
- [x] Document sharing a local library through the optional server.
  *24 December 2026:* in [desktop/README.md](desktop/README.md#sharing-this-computers-books).

**B17.11 — News as a book (P2, L)** · was desktop NEWS-1
- [x] A feed you subscribe to becomes an EPUB on a schedule, keeping a few past issues.
  *24 December 2026:* **News feeds…** on the desktop's Catalogs page, with RSS and Atom, every day or
  every week while the app is open. Pictures are left out, so no other site learns what is read.
  Issues with highlights or notes stay. Tried with a feed on the same computer. Recipes with code of
  their own are left out.

---

## Decisions needed

| Decision | Holds up | Suggestion |
|---|---|---|
| ~~Pay for an Apple Developer account, or rebuild weekly?~~ | B1.3, B1.5 | **Decided 16 December 2026:** no paid account for now. Unsigned builds, as set out in [backlog-v1.md](backlog-v1.md#no-paid-signing). |
| Who comes first: comic and manga readers, or ebook readers? | Milestones 2 and 3 | Finish milestone 2 for both, then series. |
| Do comic and manga libraries show series by default? | B10.1 | Yes for comics and manga, no for books. |
| Should a book's own font and styles be the default? | B3.1 | Test it in B2.7 before changing it. The current default is what readers know. |
| Fork flutter_readium? | B5.5 and what waits on it | The spike (21 December 2026) says no: send small changes to the plugin and to Readium. |
| Is a second book in the app worth asking the plugin's maintainers for? | B5.7 | Not now. A browser beside the app does it, and Flutter has to support several windows on an iPad first. |
| Which machine is the main server: the Pi, the home server or the VPS? | B9.1, B14.7, B1.10 | Wherever the books already are. |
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
