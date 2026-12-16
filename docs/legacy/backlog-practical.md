# Practical backlog: before reading textbooks and novels on a tablet

> **Archived 15 December 2026.** Kept for its history and evidence. Open work moved to the
> single [backlog.md](../../backlog.md), which cites these story ids. Links were updated for the move; the
> text is otherwise unchanged.

The goal is to read textbooks and novels on an **iPad mini** or an **11-inch Android tablet**.
This backlog lists what to fix first so that reading is pleasant from the first evening. It
leaves out anything that only matters later, or only on other devices.

It picks from the other backlogs ([backlog.md](backlog.md), [backlogv2.md](backlogv2.md),
[backlog-tablet.md](backlog-tablet.md)) and adds a few things they miss. Where an item
already has a story elsewhere, it links to it rather than repeating it.

- **Priority:** P0 means do it before starting to read, P1 means do it in the first weeks, and
  P2 is nice to have.
- **Size:** S is under a day, M is a few days, and L is a week or more.
- **"Today"** describes the code on 9 December 2026.

## Where things stand

**The two tablets**
- An iPad mini is 744 × 1133 points. Most 11-inch Android tablets are about 800 × 1280 dp;
  check the one you use.
- In portrait, neither is 1000 points wide. So the side panels (TAB-9) and Book Detail beside
  the library (TAB-10) only show in landscape; portrait keeps the sheets.
- In landscape, both are over 900 points wide, so **Pages: Auto** shows two pages side by side.

**Already good for reading**
- **EPUB:** sensible defaults, the settings sidebar, fonts, margins, themes, warmth, spacing,
  justification and hyphenation.
- **Marks and search:** highlights, notes, bookmarks, and search in the book.
- **Sync:** reading place, highlights and notes sync, and the app offers to continue from
  another device's place.
- **Downloads and addresses:** offline downloads with a queue and a storage limit, and home
  and away server addresses.
- **Look up:** selected words, through the system on iOS and through dictionary apps or
  Wiktionary on Android.
- **Long sessions:** the screen stays awake for 10 minutes after the last page turn. There are
  also reader brightness, a clock and battery, a rotation lock (not on Android 16) and tap zones.

**What gets in the way**
- **Installing:** an iPad build signed with the free Apple account stops opening after 7 days
  (A1.2).
- **Real devices:** the app has never run on an iPad mini or a real Android tablet (A1.1).
- **PDFs, which many textbooks are:** no search, no text selection, no highlights and no
  "go to page". Android always fits the page to the width. Night themes leave the pages white.
  The search button only shows for EPUBs.
- **Footnotes and endnotes:** they jump away from the page, and there is no way back (R4.3,
  R4.4).
- **A PDF bug:** on 9 December, a PDF in Android landscape drew its content below the page
  frame. It hasn't been looked into yet.

## Epic PR-A — On the tablets, and staying there

**PR-1 — An install that lasts (P0, S · A1.2)**
Today the app is built from source onto each device. Builds signed with the free Apple team
expire after 7 days, mid-book.
- [ ] **iPad:** choose between a paid Apple Developer account (about $99 a year, with
  TestFlight builds that last 90 days) and rebuilding every week from the Mac. Write down the
  choice and its steps in `deploy.md`.
- [ ] **Android:** a signed release APK, built by one command or in CI, and installed over the
  old one without losing downloads or the sign-in.
- [ ] **Release builds on both:** debug builds are slower and turn pages less smoothly.

**PR-2 — First evening on the real tablets (P0, M · A1.1, TAB-22)**
A one-off pass on the two tablets, before relying on them. Anything that breaks becomes a
story here.
- [ ] **Sign in and books:** sign in at home, then away from home (VPS, or the Pi once its
  tunnel has a domain). Download a novel (EPUB) and a textbook (PDF, or EPUB if that's what
  you have).
- [ ] **Offline:** read each one in airplane mode for 15 minutes, with highlights, a note and a
  bookmark. Then reconnect and check they reach the web.
- [ ] **Two devices:** read on one tablet and open the book on the other. The place and the
  marks follow, and the "Continue from…" prompt is right.
- [ ] **Checks the simulators couldn't do:**
  - the rotation lock holding against a real turn;
  - brightness down and back;
  - the battery level;
  - the screen sleeping 10 minutes after the last turn;
  - Look up on iOS.
- [ ] **Two pages on the iPad mini in landscape:** two pages are each about 560 points wide.
  Decide whether **Auto** should keep one page below a width (see PR-15).

**PR-3 — Name each device (P1, S)**
Today every device signs in as "Monterrey on iOS" or "Monterrey on Android". With two tablets
and the web, "Continue from page 14 (Monterrey on Android)" doesn't say which one.
- [x] The device name is the model ("iPad mini", "Galaxy Tab S9"), and it can be renamed in
  Settings. The server's device list and the continue prompt use it.

  *Done 9 December 2026, seen on the Android emulator.* Android sends the name from
  Settings > About (`Settings.Global.DEVICE_NAME`), else the maker and model. iOS gives apps
  only "iPad", so the hardware identifier names the iPad minis and other models are "iPad"
  or "iPhone" (not run on iOS). Devices already signed in as "Monterrey on Android" or
  "on iOS" take the model name the next time the app starts. Settings > This device
  renames it (`PATCH /api/me/devices/{id}`), which also renames the positions it saved, so
  continue prompts use the new name at once. The web lists the names under Your devices
  but can't rename yet.

## Epic PR-B — Textbooks

**PR-4 — Search in PDFs (P0, M · F1.1)**
Today the server already indexes PDF text layers for library search (F3.1), but the reader's
search button only shows for EPUBs.
- [x] Search in book works for PDFs. Each result shows the page number and a snippet, and
  opens that page. It works beside the page in landscape, like EPUB search (TAB-9).
- [x] When offline, either search the downloaded PDF on the device or say plainly that PDF
  search needs the server. Decide which after a short spike.
- [x] A scanned PDF with no text layer says it can't be searched, rather than finding nothing.

  *Done 9 December 2026, seen on the Android tablet only.* The book's search endpoint answers
  for PDFs from the server's text index, one result per page in page order, with
  `searchable: false` for a PDF without text. Offline, the app says "Search in a PDF needs
  the server": the server already has the text, and pdfium on the device would mean the
  fork question in PR-9. Choosing a result also puts the keyboard away.

**PR-5 — Go to a page, by the book's own numbers (P0, S)**
Course readings say "pages 213–240". Today you can only drag the scrubber.
- [ ] **Go to page** in Contents, and from a tap on the page number in the footer.
  *The footer is done; Contents doesn't have it yet.*
- [x] **PDFs:** use the PDF's page labels, so front matter in roman numerals doesn't shift the
  count, and "213" means printed page 213.
- [ ] **EPUBs with a page-list:** use the printed page numbers. The server already counts
  them (`print_page_count`). Show the printed page in the footer when there is one.
  *Go to page uses the page-list; the footer doesn't show the printed page yet.*

  *9 December 2026, seen on the Android tablet with a PDF numbered i–iv, then 1–21.* The
  server reads page labels with PDFium (extract version 7 rereads PDFs) and sends them as
  `pageLabels` in the book's details. The footer reads "Page 14 · 18 of 25". Search results,
  page notes and the Back pill use the printed numbers too.

**PR-6 — Back to where you were (P0, S · R4.3)**
Textbooks send you to a figure, a glossary, an endnote or the index all the time.
- [x] After any jump (a link, a footnote, contents, a search result, a bookmark, the
  scrubber or Go to page), a "Back to page 45" pill shows for a while. Tapping it returns.
  It also works across several jumps, like a browser's back.

  *Done 9 December 2026, seen on the Android tablet.* It keeps up to 20 places. Stepping
  through one search beside the page keeps one place, where the search started.

**PR-7 — Footnotes and endnotes in place (P0, M · R4.4, A1.5)**
- [x] EPUB 3 noterefs, and the usual EPUB 2 patterns, open in a popover over the page. The
  popover has a link to the full note. Without a popover, the jump still offers Back (PR-6).

  *Done 9 December 2026, seen on the Android tablet with Jane Eyre's endnotes.* Readium has
  already followed the link when the app hears of it, so the app reads the note from the
  EPUB, returns to the page and shows the note in a sheet. "Go to note" jumps, with Back.

**PR-8 — Notes on a PDF page (P0, S)**
PDF highlights need text selection, which is a large piece of work (PR-14). A note on the
page covers most of what a student needs in the meantime.
- [x] A bookmark can carry a note. In PDFs, "Add a note to this page" is in the reading
  marks, next to "Bookmark this page".
- [x] Page notes show in Notes, sync, and go into the Markdown export.

  *Done 9 December 2026, seen on the Android tablet with a second device simulated through
  the API.* Bookmarks and page notes sync as a new `mark` kind through
  `PUT /api/books/{id}/marks/{markId}` (migration 0011 widens `sync_items` and keeps its
  sequence). `/api/sync` sends marks only with `marks=1`, because older app builds stop at
  a kind they don't know; the app now skips unknown kinds too. Marks made before this move
  into the sync journal the first time the reading marks open. The web doesn't show them
  yet. Contents also says "Page 15 · now" by the printed number.

**PR-9 — The Android PDF landscape bug (P0, S)**
- [ ] Reproduce the PDF that drew content below the page frame in Android landscape on
  9 December. Fix it, or file it against flutter_readium, with a test PDF in the test
  library.

**PR-10 — Figures, tables and zoom (P1, M · R3.2)**
- [x] **EPUB images:** a tap on an image opens it full screen, with pinch zoom and pan.
  Closing it returns to the same page.
  *Done 9 December 2026, seen on the Android tablet.* Double tap zooms in on the spot. Readium
  also turns the page when the image is in the turning part of the page, so the reader goes
  back to the image's page. The caption is the image's alt text. SVG figures aren't images to
  Readium: a tap on one only turns the page.
- [ ] **Wide tables:** tables and code blocks scroll sideways instead of being cut off.
  *Seen 9 December 2026 with `textbook-features.epub`: on a tablet Readium stacks a wide
  table into one cell per line, so a five-row table runs to four pages and leaves grey marks
  at the page edge, and a long code line wraps and is justified. Both need CSS in the book's
  pages. No fork needed: flutter_readium 0.10.1 has `setCssInjections`, which adds a CSS file
  from the app's assets to every page (Android and iOS).*
- [ ] **PDFs:** pinch and double-tap zoom, and panning, work on both tablets. On Android,
  choose fit page or fit width (today it is always width). Check a two-column journal page
  in portrait.
  *Not checked: the emulator can't pinch over adb, and double tap doesn't zoom. Check on the
  real tablets (PR-2). Fit page needs the fork (PR-9).*

**PR-11 — PDFs at night (P1, M)**
Today Night and Dusk darken everything around a PDF page, but the page stays white.
- [ ] A **Dark pages** choice for PDFs in reading settings, on by default with the dark
  themes. It inverts the page's lightness and keeps the colours of figures recognisable.
- [ ] Spike first: check whether Readium's PDF views on Android and iOS can take a colour
  filter. If they can't, dim the page with the reader's brightness layer (TAB-7).
  *Android looked at on 9 December 2026: Readium's PDF view (AndroidPdfViewer) has
  `nightMode`, which inverts the page, and Readium passes the view to an
  `onConfigurePdfView` hook. flutter_readium doesn't set that hook, so this needs a small
  fork. The same hook fixes fit page: Readium never sets the fit policy, so `PDFFit.page`,
  which the app already asks for, does nothing. iOS not checked.*

**PR-12 — Study notes out of the app (P1, S · F5.5, F6.4)**
Today each book's notes export to Markdown, one book at a time.
- [x] One page lists highlights and notes from every book, with search and a filter by book.
- [x] Export all books at once as Markdown in a zip, and share it to Files or Obsidian.

  *Done 9 December 2026, seen on the Android tablet with page notes only.* The notes button
  beside search in the Library opens it. A tap on a note opens the book there. Export all
  writes one Markdown file per book ("Title - Author.md") and opens the share sheet.

**PR-13 — Math and special text in EPUB textbooks (P1, S)**
- [ ] Open a textbook EPUB with MathML, a few with SVG figures and one with sidebars, on both
  tablets. Fix what renders badly, or note it. Add the books to the reference library (R9.1).

  *Android done 9 December 2026 with a generated book, now `textbook-features.epub` in
  `tools/sample-library` with a note on what to look for. MathML (inline and display), SVG
  figures and a bordered sidebar render well. Tables and code don't (see PR-10). Still to
  do: the iPad, and a real publisher's textbook.*

**PR-14 — Highlights in PDFs (P2, L · F1.1)**
- [ ] Spike: can flutter_readium's PDF navigators select text, on both platforms? If not,
  what would a fork or a different PDF view cost?
  *Android looked at on 9 December 2026: no. The PDF library under Readium (PdfiumAndroid
  1.9.8) has no text functions, only rendering, metadata and bookmarks, so a fork of
  flutter_readium can't add selection. It needs a different PDF view (for example androidx.pdf,
  which selects text on recent Android versions; not checked which) or highlights made from the server's text of
  the page. iOS not checked.*
- [ ] Then highlights and notes on PDF text that sync like EPUB highlights.
- Later: highlight with the Pencil on the iPad mini (TAB-17).

## Epic PR-C — Novels

**PR-15 — Comfortable pages on an 8-inch screen (P1, S)**
- [ ] Check the default text size and margins on the iPad mini in portrait, the way most
  people hold it. Do it with Dynamic Type at its default and one step up.
- [ ] Decide whether **Pages: Auto** should keep one page in landscape below about 1100
  points wide, so a novel isn't two narrow columns. It would need the web to change too, to
  keep one rule.

**PR-16 — Volume buttons turn pages on Android (P1, S · TAB-3)**
One-handed reading in bed. Today it is a P2 in the tablet backlog. Promote it.
- [ ] An optional setting, off by default: volume down turns forward and volume up back, only
  while a book is open.

**PR-17 — Time left in the book (P2, S · R4.2)**
- [ ] A tap on the footer's right corner switches between minutes left in the chapter, in the
  book, and the percentage. The choice is remembered.

**PR-18 — Pinch to change text size (P2, S · R1.5)**
- [ ] A pinch on the page changes the text size one step at a time and keeps the place.

**PR-19 — The next book in a series (P2, M · F2.1)**
- [ ] Finishing a book that has a next volume offers "Start book 4". If the next volume
  isn't downloaded, it downloads (when the tablet is on Wi-Fi).

## Epic PR-D — Getting books onto the server

**PR-20 — Share to Monterrey (P1, S · F8.2)**
A course PDF usually arrives by email or from a browser, on the tablet itself.
- [ ] "Share → Monterrey" on a PDF, EPUB or CBZ, on iOS and Android, uploads it to the
  Uploads library (admin accounts) with resumable uploads (V1.5). It can download it at once.

## Not first

These are in other backlogs and can wait until reading is under way:
- **Tablet layout:**
  - TAB-11 (Split View);
  - TAB-12 (two books at once).
- **Input:** keyboards and page turners (TAB-2), unless you read with a keyboard case.
- **Other features:**
  - read aloud (F6.1);
  - reading stats (F6.3);
  - catalogs in the app (OPDS-5);
  - comic and manga work (TAB-13 to TAB-16).

## Suggested order

1. **PR-1, PR-2.** Something installed that keeps working, and a first evening on each
   tablet. What breaks reorders the rest.
2. **PR-9, PR-6, PR-7.** The PDF bug, then Back and footnotes: everyday annoyances in both
   kinds of book.
3. **PR-4, PR-5, PR-8.** Textbook PDFs you can search, jump through by page and annotate.
4. **PR-16, PR-15, PR-3.** Small comfort for novels and two devices.
5. **PR-10, PR-11, PR-12, PR-20, PR-13,** then the P2s, with the PR-14 spike early so its size
   is known.

## Open questions

- **iPad install:** a paid Apple Developer account, or a weekly rebuild (PR-1)?
- **Which Android tablet, and which Android version?** On Android 16 the rotation lock is
  hidden (TAB-6).
- **What are the textbooks?** If they are mostly PDFs, PR-4 to PR-11 come first. If they are
  mostly EPUBs, PR-6, PR-7 and PR-13 matter most.
- **Away from home:** the VPS, or the Pi once its tunnel has a domain?
