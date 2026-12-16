# Monterrey on a tablet: a better reader on the iPad and Android tablets

> **Archived 15 December 2026.** Kept for its history and evidence. Open work moved to the
> single [backlog.md](../../backlog.md), which cites these story ids. Links were updated for the move; the
> text is otherwise unchanged.

The Flutter app was designed tablet-first (plan.md: the mockups are tablet frames), and it reads
well held still in one orientation. This backlog is about everything around that: how pages
turn, how the big screen is used, long sessions on the sofa, comics at full size, the Pencil,
keyboards, and checking it all on real tablets.

It sits beside the other backlogs and doesn't repeat them:
- [backlogv2.md](backlogv2.md): A1.1 real devices, A1.4 spreads (its iPad check is still open),
  A1.5 bookmarks and footnotes, A1.7 phones and accessibility, F8.4 e-ink and extras.
- [backlog-comics.md](backlog-comics.md): server comics, AVIF, decades.
- [backlog-desktop.md](backlog-desktop.md): the desktop app.

Where a story here depends on one of theirs, it says so. P0 comes first, P1 next and P2 later.
S is under a day, M a few days, and L a week or more. Stories are for the app on iPadOS and
Android tablets unless they say otherwise.

## Where things stand

Checked on 2026-12-09 against the working tree, and on the Android tablet emulator
(`monterrey-tablet`, 2560×1600). Not yet checked on a real iPad (A1.1).

| Area | Today | Gap |
|---|---|---|
| Two-page spreads | EPUB, fixed-layout EPUB and comics, with the web's rules (A1.4): landscape and at least 900 points wide | Checked on the iPad (A1.4) |
| Panels beside the page | "Aa", Contents with reading marks, and Search in book open beside the page at 1000 points wide and over, sheets below (TAB-9) | Checked on the Android tablet; the iPad still to check (TAB-22) |
| Library grid | As many columns as the width allows; rotating shows more covers. In landscape at 1000 points and over, Book Detail opens in a pane beside it (TAB-10) | The iPad still to check (TAB-22) |
| Tap to turn | One rule everywhere (TAB-1): the outer 30% of each side, at least 80 points, turns the page; the middle shows the controls. Shown once on a tablet | A choice of zones needs a flutter_readium fork: **TAB-1** |
| Swipe to turn | Yes, everywhere | — |
| Keyboard, page-turner remotes | None in the app (the web reader has keys, plan.md S4.5.1) | **TAB-2** |
| Screen stays on | Every format, for 10 minutes after the last page turn or touch; let go on leaving the book or the app (TAB-5) | — |
| Rotation | A lock in the reader's top bar on iPads and Android tablets before 16, remembered per book (TAB-6) | Android 16 tablets ignore it: the system's quick-settings lock |
| Brightness, clock, battery | The reader's own brightness per page theme, dimming below the screen's lowest (TAB-7); an optional clock and battery (TAB-8) | — |
| Split View, Stage Manager, Android multi-window | Not checked (F8.4) | **TAB-11** |
| Comic zoom | Pinch and double-tap; fixed-layout EPUB pinches too | Fit width, zoom held across pages: **TAB-13** |
| Jumping in a comic | Scrubber with one thumbnail | **TAB-14** |
| Apple Pencil, stylus | Works as a finger | **TAB-17**, **TAB-18** |
| Trackpad and mouse | Works as a finger; no hover or right-click | **TAB-19** |
| Reduce Motion, page-turn style | Respected: page turns and the chrome don't animate; a Slide or None choice for comics and Android PDFs (TAB-4) | — |

---

## Epic TAB-A — Turning pages

**TAB-1 — One set of tap zones for every format (P0, M)**
Before this, EPUBs turned on a tap in the outer 30% of the text (Readium's own
`DirectionalNavigationAdapter`, on Android and iOS), comics in the outer thirds, iOS PDFs in
Readium's 30%, and Android PDFs not at all. Taps in the blank margins beside a reflowed EPUB
did nothing, and beside a fixed-layout page they only showed the controls.
- [x] One rule for EPUB, fixed-layout EPUB, PDF and comics, Readium's: the outer 30% of each
  side (at least 80 points) turns the page, the middle shows the controls, and a turn hides
  them. Right-to-left books turn forward on the left. The rule lives in `reader/tap_zones.dart`.
  - Comics use it in place of thirds.
  - The margins beside a reflowed or fixed-layout EPUB sit behind the reader view and use it
    over the whole width, with swipes too (`PageMargins`).
  - PDFs get it from a listener over the view that leaves drags, long presses and pinches
    alone (`TapTurns`). On Android Readium has no tap rule for PDFs. On iOS it has one, but
    flutter_readium 0.10.1 never keeps it (`PDFReaderView` doesn't hold the
    `DirectionalNavigationAdapter`, which unbinds itself when freed), so iOS PDFs didn't turn
    on a tap at all. Found on the iPad Air simulator during TAB-4; iOS PDFs use `TapTurns`
    too now.
  - Scrolling (EPUB, PDF, comics) keeps taps for the controls only, as Readium does.
- [ ] A **Tap zones** choice in reading settings: *Sides* (the default above), *Either side
  turns forward* (for one hand, with back on a swipe), and *Off* (swipes only). Put off: EPUB
  taps are turned in Readium's native code, so the choice needs a fork of
  flutter_readium with Kotlin and Swift changes (and a Mac to build the Swift half).
- [x] The first time a book whose pages turn on a tap is opened on a tablet (shortest side 600
  points and up), the zones show for 4 seconds once the first page is drawn: the sides tinted,
  each labelled on a chip. A tap closes it without reaching the page; Reduce Motion skips the
  fade. Shown once per device (`tapZonesShown`).
- [x] Tapping a highlight, a link or a footnote in an EPUB still does that: Readium handles
  them before its own tap rule, and the margin layer only gets what falls outside the text.
  A link in an Android PDF may also turn the page; none of the sample PDFs has one.
- [x] Tests in `test/tap_zones_test.dart`: the zone maths (both directions, narrow widths,
  13-inch iPad sizes), the margins (zones, right to left, scrolling, swipes), tap turns (a
  drag, long press or pinch isn't a tap) and the hint.

  Done 9 December 2026, checked on the Android tablet emulator: the hint over My Ántonia, the
  left and right margins of a two-column EPUB, a right-to-left comic (a tap on the left turns
  forward), and a PDF (one page per tap, both ways). On the iPad Air 13-inch simulator
  (during TAB-4): a PDF (tap and swipe), the margins and text of an EPUB, and a comic. The
  hint itself wasn't looked at on the iPad. The hint shows
  the zones over the whole width; inside the text Readium measures its 30% from the text's
  edges, a little further in.

**TAB-2 — Keyboards and page-turner remotes (P0, M)**
Many tablet readers use a keyboard case or a Bluetooth page turner, and page turners send arrow
or Page Up and Page Down keys.
- [ ] In the reader: → ↓ Space Page Down turn forward; ← ↑ Shift-Space Page Up turn back
  (swapped for right-to-left books where the key has a direction). Home and End go to the
  start and end of the chapter.
- [ ] ⌘F (Ctrl-F on Android) searches the book, ⌘B adds or removes a bookmark, ⌘T opens
  Contents, ⌘D toggles the dark page theme, Esc closes a panel or the reader.
- [ ] On iPadOS, holding ⌘ lists the shortcuts (the system shortcut overlay); on Android,
  Meta-/ does the same.
- [ ] Keys work in all four engines, and don't fire while a text field (a note, search) has
  focus. Readium's `DirectionalNavigationAdapter` already turns EPUB pages on arrow keys, so
  check what it covers before adding our own. It should do iOS PDFs too, but flutter_readium
  drops it there (TAB-1), so iOS PDFs need our own keys.
- [ ] Checked with a hardware keyboard on the iPad and an Android tablet, and with one cheap
  Bluetooth page turner.

**TAB-3 — Volume buttons turn pages on Android (P2, S)**
- [ ] An optional setting: volume down turns forward, volume up turns back, only while a book
  is open. Off by default. (iOS doesn't allow this.)

**TAB-4 — Page-turn style (P2, S)**
- [x] A **Page turn** choice in reading settings: *Slide* or *None* (an instant turn, kinder
  to some eyes and to slow tablets). It's kept on the device, not synced
  (`Session.pageTurn`). Reduce Motion (iOS) and Remove animations (Android) force *None*:
  the choice is greyed out, with a line saying why. It applies to comics and Android PDFs,
  where pages turn; elsewhere it isn't offered.
  - Comics: a turn without the slide shows the next page in the same frame. Pages that have
    arrived are handed to the page at once (`ComicEngine.loaded`); before, a jump showed an
    empty page for a few frames.
- [x] What flutter_readium allows (0.10.1):
  - Its Dart API always asks for an animated turn (`FlutterReadium.goForward` takes no flag,
    and the reader widget drops the one it's given), but the native views read one. The app
    sends `goForward`/`goBackward` with `false` to the reader view's own channel
    (`reader/page_turns.dart`), finding the view's id under the reader widget.
  - Readium's own taps in an EPUB's text never slide (its `DirectionalNavigationAdapter`
    defaults to an instant turn, on Android and iOS). So EPUB margin taps now turn without the
    slide too, and EPUBs don't offer the choice. A slide for EPUBs needs the fork TAB-1's Tap
    zones choice is waiting on (`animatedTransition: true`).
  - iOS PDFs never slide, whatever Readium is asked, so they don't offer it either.
- Done 9 December 2026. Checked by recording the screen and counting the frames between two
  pages: on the Android tablet emulator, comics (Slide 8 frames, None 0, both ways), PDFs
  (Slide about 20, None 0) and EPUB margins (0, with Slide chosen); on the iPad Air 13-inch
  simulator, comics (Slide 14, None 0, both ways), PDFs and EPUBs (0). The greyed-out choice
  checked on Android only. Tests in `test/page_turns_test.dart`.

---

## Epic TAB-B — Comfort for long sessions

**TAB-5 — Keep the screen awake in every reader (P0, S)**
Readium keeps the screen on for EPUB and PDF, for 30 minutes after the last touch. The comic
reader has no wakelock, so a long manga page can go dark mid-read.
- [x] Comics hold the same wakelock as Readium, renewed on every page turn and zoom.
- [x] One timeout for every format, set in one place: 10 minutes after the last page turn by
  default, so a tablet left on the sofa still sleeps.
- [x] Leaving the reader, or the app going to the background, releases it at once.
- Done 9 December 2026. `reader/screen_awake.dart` (`readerAwakeTimeout`, 10 minutes) holds
  the system wakelock (wakelock_plus, which flutter_readium uses too) from the reader page:
  on opening, on every page turn and on every touch over the book (a zoom, a scroll). The
  wakelock is one flag for the app, and flutter_readium still sets it on touches and clears it
  30 minutes on; the reader's own 10-minute timer clears it first. Checked on the Android
  tablet emulator (`dumpsys power`: Monterrey's screen lock held in a comic, an EPUB and a PDF,
  gone on leaving the book and in the background, back on return) and on the iPad Air 13-inch
  simulator (the idle timer off in a comic, an EPUB and a PDF, on again after leaving). The
  10 minutes themselves are checked by tests only (`test/screen_awake_test.dart`).

**TAB-6 — Lock the rotation while reading (P1, S)**
The system lock is a reach into Control Center, and some books want one orientation (a manga
volume in portrait, a comic of spreads in landscape).
- [x] A lock button in the reader's top bar holds the orientation the tablet is in now. It is
  remembered per book, like the comic layout.
- [x] It applies only in the reader; the library still rotates.
- [x] Doesn't apply in Split View or Stage Manager, where the window decides.
- Done 9 December 2026 (`reader/rotation_lock.dart`), with two platform limits found:
  - **Android 16** ignores an app's orientation on screens 600 dp and wider for apps that
    target API 36 ([Android 16 changes](https://developer.android.com/develop/adaptive-apps/guides/app-orientation-aspect-ratio-resizability)).
    A manifest opt-out exists for API 36 only and goes with API 37, so the button isn't
    offered there (the app asks for the Android version on `dev.monterrey/device`); the
    quick-settings rotation lock is a swipe away. Android 15 and older tablets get
    portrait or landscape, either way up. Only an Android 16 image is installed here, so the
    working lock on older Android isn't checked; on Android 16 the request was confirmed
    ignored (`USER_LANDSCAPE` asked, the screen turned anyway), then the button hidden.
  - **iPadOS 26** ignores an app's orientations too; Apple's way is
    `prefersInterfaceOrientationLocked` (TN3192), which keeps the orientation the iPad is in
    now. The app's Flutter view is `MonterreyViewController` (`AppDelegate.swift`, set in
    `Main.storyboard`). A book saved in landscape and opened in portrait isn't turned: the
    lock takes hold once the iPad is turned the book's way.
  - Tablets only (shortest side 600 points), and only with the whole screen: half the
    screen or less in either direction counts as a window.
  - Checked on the iPad Air 13-inch simulator: the button, saved per book, the system asked
    to hold on opening and let go on leaving, nothing asked for a landscape book held in
    portrait. Turning the simulator needs its window, which this headless run didn't have,
    so the lock holding against a real turn is for TAB-22.

**TAB-7 — Brightness in the reader (P1, S)**
- [x] A brightness slider in "Aa", under warmth, that changes only the reader's screen
  brightness and goes back when you leave. It goes below the system minimum with a dimming
  layer, for reading in a dark room beside someone asleep.
- [x] Remembered per page theme (a Night brightness and a Paper brightness), not synced.
- Done 9 December 2026 (`reader/reader_brightness.dart`, screen_brightness 2.1). Unset, it
  says System and sits where the system is; *Use system* goes back. The bottom fifth of the
  slider keeps the screen at its lowest and lays up to 60% black over the whole reader. Auto
  is remembered as Paper or Night, whichever it shows. Android sets it on the app's window
  only; on iOS the plugin hands the system's back when the app leaves the front.
  Checked on the Android tablet emulator: the window's brightness (0.96, then 0.01 with the
  dark layer), the display reporting Monterrey's override, Paper and Night kept apart, *Use
  system*, and nothing left after leaving the book. On the iPad simulator the slider, the
  dark layer and leaving were checked; the simulator's screen brightness never changes, so
  the iPad's own brightness is for TAB-22.

**TAB-8 — Clock and battery in the reader (P2, S)**
The reader hides the status bar, so a long session loses the time.
- [x] An optional clock (and battery level on Android, where the app may read it) in the
  footer's corner, shown with the chrome hidden too, in the tertiary text colour.
- Done 9 December 2026 (`reader/reader_clock.dart`), off by default, *Clock and battery* in
  "Aa". iOS may read the battery too, so both show it (`dev.monterrey/device`, without
  battery_plus, whose Linux side clashes with bonsoir's). With the controls up it sits in the
  middle of the footer; hidden, in the bottom corner (on a small backing over comic and PDF
  pages). Updated on the minute. Checked on the Android emulator (time and battery, in an
  EPUB, a PDF and a comic) and on the iPad simulator (time only: the simulator has no
  battery).

---

## Epic TAB-C — Using the big screen

**TAB-9 — Panels beside the page (P1, M)**
"Aa" opens beside the page on wide screens (R1.1); the rest still cover it.
- [x] At 1000 points wide and over, Contents, Reading marks (bookmarks, notes, quotes) and
  Search in book open as the same sidebar, and the page reflows beside them, as with "Aa".
- [x] Choosing a chapter, a mark or a result moves the page and keeps the panel open, so you
  can step through search results.
- [x] Only one panel at a time; the top bar shows which is open.
- [x] Below 1000 points, nothing changes: sheets as now.
- Done 9 December 2026. `pages/reader_side_panel.dart` is the one sidebar frame (340 points,
  a Done button); the reader page holds which panel is open, so opening one closes another,
  the system back gesture closes it first, and its top-bar button sits on an accent tint.
  Search beside the page keeps its words and results when closed and opened again, marks the
  match on the page, and the keyboard goes over the book instead of squeezing it. Checked on
  the Android tablet emulator in landscape (1280 points): Contents moved Persuasion to
  chapter IV and stayed open, two "Bath" results in turn, Search swapped for "Aa", a comic's
  bookmark opened page 1 with the panel still open; in portrait (800 points) Contents is the
  bottom sheet as before and closes on a chapter. Widget tests in
  `test/reader_panels_test.dart` and `test/reading_marks_widget_test.dart`. Not yet seen on
  the iPad (TAB-22).

**TAB-10 — Library and Book Detail side by side (P1, M)**
- [x] In landscape at 1000 points and over, tapping a cover shows its details in a pane on the
  right, and the grid stays on the left with the cover marked. Read and Download work from
  the pane.
- [x] Back and the system back gesture close the pane before they leave the library.
- [x] Portrait and phones keep today's full-screen Book Detail.
- Done 9 December 2026. `bookDetailBeside` in `pages/library_page.dart` is the rule
  (landscape, 1000 points and over, so an iPad mini held sideways too); the pane takes about
  two fifths of the width (420 to 560 points). Book Detail in the pane has Close instead of
  Library, and tells the shelf when a book was read or changed, so progress, status and the
  download badge update beside it. Tapping the marked cover again closes the pane; the shelf
  keeps the tapped cover in view as it narrows. The long press on Continue reading and the
  titles in text search results use the pane too. Turning to portrait, or a narrower window,
  carries the open book on as the full page. Checked on the Android tablet emulator: Moby
  Dick, then Persuasion in the pane; Continue and back with 8% shown in the pane and the
  card; Download, Remove download and Download again with the badge following; system Back
  closing the pane; Bleak House turning into the full page in portrait. Tests in
  `test/library_pane_test.dart`. Not yet seen on the iPad (TAB-22).

**TAB-11 — Split View, Slide Over, Stage Manager and Android multi-window (P1, M)**
Takes over F8.4's "Split View and Stage Manager on iPad".
- [ ] The reader works at a third of an iPad's width (a phone layout), in Slide Over, and in a
  freely sized Stage Manager or Android freeform window.
- [ ] Resizing the window keeps the place (TAB-21) and moves between one and two pages by the
  spread rules.
- [ ] Notes, highlights and the chrome fit at every size; nothing is cut off by the window's
  corners.
- [ ] Checked on an iPad in Split View with Notes or Safari beside it, and on an Android tablet
  in split screen.

**TAB-12 — Two books at once (P2, M)**
- [ ] On iPadOS, a book can open in its own window (a new scene), so a novel and its
  companion, or two issues, sit side by side. Android does the same with a second task.
- [ ] Each window keeps its own place and syncs as now.

Needs a spike: Flutter's support for more than one window on iPadOS and Android.

---

## Epic TAB-D — Comics and manga on a big screen

**TAB-13 — Zoom that suits a tablet (P1, M)**
- [ ] A **Fit** choice for comics and PDFs: *Page* (now), *Width* (scrolls down the page, then
  turns), and *Height*. Remembered per book. *Width* is the useful one for a portrait page on
  a landscape tablet.
- [ ] Double-tap zooms to 2× on the point tapped, and double-tap again fits.
- [ ] While zoomed, a swipe pans, and only a swipe at the page's edge turns it. A turned page
  starts at the top of the same column for left-to-right books, the right for manga.
- [ ] On a two-page spread, zoom works across both pages.

**TAB-14 — A pages grid for jumping (P1, M)**
- [ ] "All pages" in the reader's menu shows every page as a thumbnail grid, current page
  marked, bookmarks flagged. Tapping one goes there.
- [ ] Thumbnails come from the server's resized pages, or the downloaded archive, and load as
  they scroll into view, without holding every page in memory.
- [ ] For PDFs too; for fixed-layout EPUBs if Readium can give us page images.

**TAB-15 — Vertical scrolling at a readable width (P1, S)**
In landscape, a webtoon strip at the full width of a tablet is enormous and slow to scroll.
- [ ] Vertical scrolling has a **Width** choice: *Fit* (now), or 60%, 75% of the screen, centred
  on the page background.
- [ ] Defaults to 75% in landscape at 1000 points and over.

**TAB-16 — Panel by panel (P2, L)**
- [ ] An optional guided view: each tap moves to the next panel, zoomed to fit, in reading
  order (right to left for manga).
- [ ] Panels are found on the server once per page (or come from ComicInfo or EPUB region data
  where a book has it), and cached. A page with no clear panels shows whole.

Needs a spike: panel detection quality on the sample library and the manga shelves.

---

## Epic TAB-E — Pencil, stylus and pointer

**TAB-17 — Highlight with the Pencil (P1, L)**
- [ ] Dragging the Apple Pencil (or an Android stylus) across text highlights it at once in
  the last colour used, with no selection menu. A finger still selects as now.
- [ ] Tapping a highlight with the Pencil opens its note.
- [ ] A Pencil double-tap or squeeze toggles the chrome.

Needs a spike first (S): whether flutter_readium passes the pointer kind through, or the page
needs a layer over it that tells the Pencil from a finger.

**TAB-18 — Handwriting in notes (P2, S)**
- [ ] Scribble on iPadOS and stylus handwriting on Android write into every text field: note,
  search, quote note, server address. Check that nothing turns it off.

**TAB-19 — Trackpad and mouse (P2, M)**
- [ ] The pointer hides after two seconds still in the reader; moving it shows the chrome only
  near the top and bottom edges.
- [ ] A scroll wheel or two-finger scroll turns pages in paged mode.
- [ ] Hover shows covers as raised and buttons as hovered; secondary click on a cover opens its
  menu (Download, Mark finished, Add to collection).

**TAB-20 — Drag and drop (P2, M)**
- [ ] Dropping an EPUB, PDF or comic file from Files (or another app in Split View) on the
  library adds it, as F8.2's Share to Monterrey does.
- [ ] Dragging a selected quote out of the reader drops its text, with the book's title and
  author, into another app.

Depends on F8.2.

---

## Epic TAB-F — Checking on real tablets

**TAB-21 — The place holds through rotation and resizing (P0, S)**
The EPUB engine already keeps an anchor while the window changes (rotation, the sidebar), but
nothing tests it end to end.
- [ ] An integration test opens an EPUB in the middle of a chapter, rotates (and resizes, and
  opens the sidebar) 20 times, and ends within the same paragraph it started on.
- [ ] The same for a fixed-layout EPUB, a PDF and a comic: the same page, or the spread that
  holds it.

**TAB-22 — A tablet check before each release (P0, S)**
- [ ] A short checklist, run like PAR-7 before each release, on: an iPad Air (11-inch), an iPad
  mini (the smallest iPad screen), a 13-inch iPad if one can be borrowed, and an Android tablet
  (the emulator and one real device).
- [ ] It covers: open each format; turn pages by tap, swipe and key; rotate mid-chapter;
  spreads; "Aa" and the panels beside the page (TAB-9, not yet seen on an iPad); Book Detail
  beside the library (TAB-10, the same); highlights; Split View; a comic at full zoom; offline reading.
  From TAB-B, what the simulators couldn't show: the rotation lock holding against a real
  turn on an iPad and on an Android 15 tablet, the iPad's own brightness going down and back,
  the battery level on an iPad, and the screen sleeping 10 minutes after the last page turn.
- [ ] Results go in a dated table in this file. Closes the iPad checks still open in A1.4 and
  backlog-comics.md.

**TAB-23 — Smooth on a big screen (P1, M)**
- [ ] Release-build page turns on the iPad and an Android tablet: p95 frame time ≤ 16.7 ms
  (and ≤ 8.3 ms on 120 Hz iPads), for EPUB, PDF and comics.
- [ ] A 2732×2048 comic page decodes without a visible blank, and paging through a 600-page
  volume holds memory flat.
- [ ] Measured in a repeatable way and written down, so later changes can be compared.

## Suggested order

1. **TAB-5, TAB-21, TAB-1** (TAB-1 and TAB-5 done, TAB-1 apart from the choice). The screen stays on, the
   place never moves, and taps turn pages the same way everywhere. These are the everyday
   annoyances.
2. **TAB-2, TAB-22.** Keyboards and page turners, then the first real iPad check (with A1.1).
3. **TAB-9, TAB-13, TAB-15, TAB-6** (TAB-9 and TAB-6 done). The big screen and comics.
4. **TAB-11, TAB-10, TAB-14, TAB-7, TAB-23** (TAB-10 and TAB-7 done).
5. **The rest** as P2, with the spikes (TAB-12, TAB-16, TAB-17) first so their sizes are known.

## Open questions

- Should the tap zones (TAB-1) and fit choices (TAB-13) sync between devices, like the reading
  settings, or stay per device? A phone and a tablet may want different ones.
- Is a 13-inch iPad available for TAB-22, or should the 11-inch Air stand in for it?
- Does the web reader on iPad Safari need the same tap zones and keys? It has keys already
  (plan.md S4.5.1); its tap zones are its own.
