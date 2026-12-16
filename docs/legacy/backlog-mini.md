# iPad mini backlog: fast and cool on an iPad mini 6

> **Archived 15 December 2026.** Kept for its history and evidence. Open work moved to the
> single [backlog.md](../../backlog.md), which cites these story ids. Links were updated for the move; the
> text is otherwise unchanged.

The goal is for the app to feel quick on an **iPad mini 6** and to stay that way for an evening
of reading: fast to open, smooth page turns, no blank pages, and no heat or battery drain worth
noticing. This backlog is about performance only. Features and layout for the mini are in
[backlog-practical.md](backlog-practical.md) and [backlog-tablet.md](backlog-tablet.md).

It builds on the performance stories elsewhere (R8.1 to R8.3 in [backlog.md](backlog.md), TAB-23
in [backlog-tablet.md](backlog-tablet.md)) and makes them concrete for one device. Where an item
already has a story, it links to it rather than repeating it.

- **Priority:** P0 means do it before relying on the mini, P1 means do it in the first weeks,
  and P2 is nice to have.
- **Size:** S is under a day, M is a few days, and L is a week or more.
- **"Today"** describes the code on 9 December 2026.

## Where things stand

**The device**
- **Chip and memory:** an A15 Bionic with 4 GB of RAM. That is plenty of speed, but memory is
  the tightest resource. iPadOS ends apps that use too much, and EPUBs are drawn in a web view
  whose memory counts too.
- **Screen:** 8.3 inches, 2266 × 1488 pixels, 744 × 1133 points at 2×. It refreshes at
  **60 Hz**, so every frame has 16.7 ms. There is no ProMotion.
- **Display quirk:** the panel refreshes along its long edge. In portrait, vertical scrolling
  can look tilted ("jelly scrolling"). Software can't fix it, but it affects which scroll modes
  feel good.
- **Battery and heat:** a small battery and a small case. Steady background work shows up as
  battery drain and warmth sooner than on an 11-inch tablet.

**What is known**
- An iPad mini 6 is attached to the MacBook Pro for testing, so profile builds, Xcode and
  Instruments can reach it directly.
- The app hasn't run on it yet (PR-2), and nothing has been measured on any real iPad.
- Debug builds are much slower than release builds. Nothing here can be judged in debug (PR-1).
- The iOS app targets iOS 15 and uses Flutter's default Impeller renderer. EPUBs are drawn by
  Readium in a WKWebView, and PDFs by Readium's PDFKit view.

**Likely costs in the app's own code** (found by reading it, not by measuring)
- **The library waits for sync:** it calls `session.syncNow()` and waits for it before loading
  the shelf (`library_page.dart`, `_load`). On a slow away connection, the library waits too.
- **Covers are decoded at full size:** they are drawn from `FileImage` with no target size
  (`common.dart`, `library_page.dart`), so a large cover in a small grid cell is decoded in
  full.
- **The comic reader decodes a lot:** it keeps up to 15 pages (7 on each side) at 1600 pixels
  wide (`comic_engine.dart`). Decoded, a 1600 × 2400 page is about 15 MB, so 15 pages would be
  about 230 MB. Flutter's image cache holds 100 MB by default, so in practice it throws
  decoded pages away and decodes them again.
- **Regular wake-ups:** sync polls the server every 30 seconds and sends progress every
  10 seconds (`sync_client.dart`). With an away address, the network check also runs every
  30 seconds (`session.dart`). Each one wakes the Wi-Fi radio.
- **Sync reads everything:** after each sync change, the whole sync cache is read into memory
  (`sync_journal.dart`, `snapshot`). This is fine now but grows with every highlight and note.

## Epic MINI-A — Measure first

**MINI-1 — Profile on the mini (P0, S · PR-1)**
- [ ] Build in **profile** mode on the MacBook Pro for the attached mini, and attach Flutter
  DevTools and Instruments (Time Profiler, Allocations, Core Animation, Energy Log). Write
  down the steps in `deploy.md`.
- [ ] **Signing:** a free Apple team's build also expires after 7 days. Note what the PR-1
  choice means for profiling.

**MINI-2 — Baseline numbers (P0, S)**
Every later story is judged against these numbers. Measure on a release or profile build, at
50% brightness, on Wi-Fi at home, with the mini at room temperature.
- [ ] A table in `docs/perf-mini.md` with the date, the iPadOS version and the build. Its rows:
  - **Cold start:** from tap to a library you can use.
  - **Library scroll:** p95 frame time, through 200 books.
  - **Open a book:** a downloaded EPUB, PDF and comic, from tap to the first readable page.
  - **Page turns:** p95 frame time for an EPUB, a PDF and a comic, in portrait and landscape.
  - **Settings:** a text size change and a font change, until the page settles (R8.2).
  - **Memory:** the app plus WebContent after 30 minutes of each format.
  - **Battery:** the percentage used in an hour of EPUB reading.
- [ ] **The same books each time:** from `tools/sample-library`, plus three heavy real ones:
  - a long novel (over 5,000 positions);
  - a 500-page scanned PDF textbook;
  - a 300-page comic of large pages.

  Write down which books they are.
- [ ] Steps anyone can repeat, so later changes can be compared (TAB-23).

**MINI-3 — Frame timings from the app (P1, S)**
- [ ] A hidden switch in Settings logs Flutter's frame timings
  (`SchedulerBinding.addTimingsCallback`) to a file, with the p50, p95 and p99 per screen.
  It can be shared from the device, for reading sessions away from the MacBook Pro.

## Epic MINI-B — Opening and the library

**MINI-4 — The library shows without waiting for sync (P0, S)**
Today the library waits for a full sync before loading the shelf.
- [ ] The cached shelf shows at once. Sync and the server's list refresh it in place, without
  a jump in the scroll position.
- [ ] **Target:** the library can be used within 300 ms of the reader closing, even when away
  from home.

**MINI-5 — Covers decoded at the size shown (P0, S)**
- [ ] Decode covers at the cell's width × the device pixel ratio (`ResizeImage` or
  `cacheWidth`), for the grid, the Continue card and Book Detail.
- [ ] **Targets:** library scroll at p95 ≤ 16.7 ms, and image cache memory after scrolling
  200 books under a written budget.

**MINI-6 — Cold start (P1, M)**
- [ ] A cold start reaches a usable library in under 1.5 seconds on the mini (release build).
- [ ] Trace what runs before the first frame (secure storage, account load, sync snapshot,
  the download queue, address choice). Defer anything the library doesn't need to show.

## Epic MINI-C — Reading

**MINI-7 — Smooth EPUB page turns (P0, M · R8.1, TAB-23)**
- [ ] **Target:** p95 ≤ 16.7 ms for page turns, in portrait and landscape, with two pages in
  landscape. Measure both swipe and tap.
- [ ] **Check the Flutter layers over the web view:** the footer, clock, brightness layer and
  tap zones. Check that they don't rebuild or repaint on each turn. On iOS, Flutter widgets
  above a platform view cost extra compositing, so keep only what's needed above it while
  turning.
- [ ] **Check the work that runs when the place changes:** saving progress, sending it every
  10 seconds, and the footer's page label. None of it should run during the turn's animation.

**MINI-8 — Settings feel instant (P1, S · R8.2)**
- [ ] On the long novel, a text size change settles within 150 ms. A font or spacing change
  shows a quiet progress state rather than a frozen page.

**MINI-9 — Long books open fast (P1, M)**
- [ ] A downloaded book over 5,000 positions opens to a readable page in under 1 second.
- [ ] **Measure the parsing:** decoding `book.positions` (`epub_engine.dart`) and the contents.
  If it takes more than a frame, do it off the UI isolate or cache it in parsed form.
- [ ] Go to page, the contents and search in the book stay responsive on the long novel.

**MINI-10 — Big PDFs (P1, M)**
- [ ] **The 500-page scanned PDF:** fast scrolling shows a page within 250 ms of stopping, with
  no blank pages left.
- [ ] Memory stays flat over 30 minutes of reading.
- [ ] Two pages in landscape don't double the time to show a page.
- [ ] PDF search (PR-4) returns its first results within 1 second on Wi-Fi.

**MINI-11 — Comics within memory (P0, M · TAB-23)**
- [ ] **Size the decode window and the image cache together.** Decode the current page and its
  spread partner at full width. Keep the next 2 pages and the previous 1 decoded, and only the
  compressed bytes of the rest. Then turning never waits, and memory stays in budget.
- [ ] **Decode width:** decode at the mini's need. That is 1488 pixels in portrait, or about
  1133 per page in landscape, and up to 2266 pixels for a spread shown alone, rather than a
  fixed 1600.
- [ ] **Target:** paging through the 300-page comic holds memory flat, with no visible blank.

**MINI-12 — A memory budget and memory warnings (P0, M · R8.3)**
- [ ] **Write a budget:** the app and the web view together, per format, from the MINI-2
  numbers. Keep it well below what makes iPadOS end the app.
- [ ] **On a memory warning** (`didHaveMemoryPressure`), release what can be rebuilt: the
  comic reader's page maps, cover futures and search results. Flutter already clears its
  image cache, but not the app's own maps.
- [ ] **After iPadOS ends the app in the background,** reopening it returns to the same page.
  Check this with Xcode's "Simulate Memory Warning" and by ending the app by hand.

## Epic MINI-D — Battery and heat

**MINI-13 — Quiet while reading (P1, M · R8.3)**
- [ ] **While a book is open and nothing changes:**
  - nothing repaints (check with Instruments' Core Animation and Flutter's repaint rainbow);
  - the clock wakes once a minute (as it does today);
  - no animation runs in the background.
- [ ] **Fewer radio wake-ups while reading:**
  - poll for sync every 2 minutes instead of 30 seconds;
  - send progress on a page turn after a quiet period, not every 10 seconds;
  - stop the away-address check while the network hasn't changed.

  Other devices still see the place within a minute of putting the mini down.
- [ ] **Target:** an hour of EPUB reading at 50% brightness uses no more battery than Apple
  Books for the same book (R8.3).

**MINI-14 — Low Power Mode (P2, S)**
- [ ] With Low Power Mode on (`ProcessInfo.isLowPowerModeEnabled`), sync polls less often, and
  downloads wait unless asked for.
- [ ] Page turns still feel smooth when iOS limits the frame rate.

**MINI-15 — No heat in long sessions (P2, S)**
- [ ] After an hour of reading each format, `ProcessInfo.thermalState` is still nominal. Log it
  with MINI-3.

## Epic MINI-E — Downloads and sync in the background

**MINI-16 — Downloads don't disturb reading (P1, S)**
- [ ] While a 300 MB comic downloads, page turns in an open EPUB keep their p95 target.
- [ ] **Off the UI isolate:** unpacking, checksums and writing the book's details (positions,
  pages) all run elsewhere.

**MINI-17 — Sync that scales with notes (P2, S)**
- [ ] With 5,000 highlights and notes, a sync change refreshes the app in under 50 ms. The
  Notes page (PR-12) opens in under 300 ms.
- [ ] **If it doesn't,** read the sync cache per book and apply changes as they arrive, instead
  of reading all of it after each change.

## Epic MINI-F — The mini's screen

**MINI-18 — Scroll modes and the portrait refresh (P2, S)**
- [ ] Look at the vertical scroll modes in portrait: PDF scrolling, comics scrolled
  vertically, and webtoons. Note where the tilt is distracting.
- [ ] If it is, make paged layouts the default in portrait on the mini, and leave scrolling as
  a choice.

## Suggested order

1. **MINI-1, MINI-2.** Nothing else can be judged until there are numbers from a real mini.
2. **MINI-4, MINI-5, MINI-11.** Cheap fixes to costs already visible in the code.
3. **MINI-7, MINI-12.** Page turns and memory, the two that decide whether reading feels good.
4. **MINI-13, MINI-3, MINI-9, MINI-10, MINI-16, MINI-6, MINI-8.**
5. **The P2s:** MINI-14, MINI-15, MINI-17 and MINI-18.

Measurements reorder the rest: a slow path that doesn't show up on the mini drops down the list.

## Open questions

- **Which iPadOS version is on the mini?** Some checks differ on iPadOS 26.
- **Which real books are the heavy ones** for MINI-2: the longest novel, the biggest
  scanned textbook and the largest comic?
- **How fast should another device see the mini's place?** This sets the polling intervals in
  MINI-13: within a minute, or only when the mini is put down?
