# Monterrey reader backlog: quality and sensible defaults

> **Archived 15 December 2026.** Kept for its history and evidence. Open work moved to the
> single [backlog.md](../../backlog.md), which cites these story ids. Links were updated for the move; the
> text is otherwise unchanged.

This backlog is about one thing: making Monterrey a reader that feels finished the moment
you open a book, the way Apple Books does. Most people should never need to open settings.
When they do, the controls they want (text size, font, margins) are right there in a
settings sidebar, and every change shows up immediately on the page behind it.

It follows on from [plan.md](../../plan.md) (M0–M6) and uses the same conventions:

- **Priority:** P0 is needed for a quality release, P1 should follow soon after, and P2 is nice to have.
- **Size:** S is under a day, M is a few days, and L is a week or more.
- **"Today"** notes describe what the code does now (December 2026), so each story starts from facts.

## Status (2026-12-01)

Group 1 of the suggested order (section 4) is implemented on all three sides. The web reader
is verified end to end by [web/e2e/reading-defaults.mjs](../../web/e2e/reading-defaults.mjs). The app
was checked on the iPad Air (13-inch, M2) from screenshots: the sidebar, following the system
text size, line length, and keeping the place through a size change mid-chapter. Not yet checked
on a real Android device, and Reset and the margin choices weren't tapped through on the iPad.

That iPad check also found and fixed a bug from before group 1: **no book opened on iOS**. The app
passed Readium a `file://` URL, which the iOS plugin reads as a literal path. It now passes the
plain path. Open failures are now logged to `Documents/reader-errors.log` in the app's container,
and Report copies the full error.

Also done alongside group 1:

- **Section names:** contents entries pointing at `#sections` inside one chapter file now start
  at their own positions. They're computed at scan time (extraction version 2; older books are
  re-extracted once). Downloaded books refresh their cached details, so labels like Continue
  Reading's are right ("1.1 …", not the chapter's last section). "Min left in chapter" counts to
  the end of the chapter, not the section. Limit: sections shorter than about 1 KB of text share
  a position, so in those the label can name the later section.
- **Cover size:** a slider on the Library shelf (app and web) sets the cover width, and the grid
  fits as many columns as that allows. Each device remembers its own setting.
- **Night palette:** a darker, almost black coffee (`#110C09`), across the app's dark theme.

| Story | Status | Notes |
|---|---|---|
| R2.6 one definition | Done | [design/reading-settings.json](../../design/reading-settings.json) is generated into Dart, TypeScript and Go by `make tokens`, and `make tokens-check` fails if a copy is stale. |
| R2.7 migrate readers | Done | Settings format v2 stores only chosen values. The server converts v1 requests (older apps) and stored v1 rows, and the app and web convert their local caches the same way. All three are tested with the same cases, and a real stored row was checked. |
| R2.1 text size | Done | 11 steps (13–36 px). Until you pick one, the size follows the system text size: Dynamic Type or the Android font size in the app, the browser's default font size on the web. |
| R2.3 margins | Done | Narrow / Normal / Wide target about 80 / 66 / 55 characters a line. Measured on the web: 78 / 64 / 53. The app measures its fonts with Flutter's text layout and sizes the column to match. On the iPad, Normal measured 62 / 59 / 56 characters at 17 / 21 / 23.5 px: it runs short at larger sizes, probably because Readium's gutter on iOS grows with the font. To tune. Two-page spreads are still R3.1, so the app now forces one column. |
| R3.3 keep place | Done (web, iPad) | On the web the anchor is the first words on the page, returned to by text, and held through a run of changes. Verified through the sidebar opening and closing, size, margin and font changes. In the app, iOS reports positions without text, so the return uses progression. It also waits until Readium has gone quiet (400 ms without position reports): returning earlier lost to iOS's own post-reflow restore and drifted a page or two. Verified on the iPad mid-chapter. |
| R1.1 sidebar | Done (web, iPad) | At 1000 px wide or more, the page reflows beside a 340 px sidebar. `Esc`, `A` and Done close it, and page turns keep working beside it. On the app, Back closes it. Narrower screens keep the bottom sheet. |
| R1.2 order | Done | Text size, font list (each name in its own face), margins, page colour, warmth, page turns / scroll, Customize, Reset. Comics show page colour, warmth and their own layout and direction options. |
| R1.4 reset | Done | Clears every chosen value and syncs. No confirmation step yet (the story asks for one when more than three values would change). |
| R3.1 two-page spreads | Done (web) | **Pages: Auto** (the new default) shows two pages in landscape windows at least 900 px wide, so every iPad held sideways; One page and Two pages are fixed choices. Readium still drops to one page when two wouldn't each fit 40 characters a line (for example beside the open sidebar). Checked on an emulated iPad at 1180 × 820 (two pages) and 820 × 1180 (one). Not done: a first page on the right, which reflowable EPUBs don't have in practice; the app. |
| R5.2 smart spreads | Done (web) | Comics also default to **Auto** (pairs in the same landscape windows). In pairs the cover is alone, a double-page spread is alone across the width, and pairing restarts after it. Manga pairs read right to left. Checked on the emulated iPad with the sample comic and manga. Not done in the app. |

---

## 1. Principles

These decide every default and every argument about adding a setting.

1. **Great without touching anything.** A new reader opens a book and it looks right: a
   comfortable size, a measure of about 60–75 characters, the book's own design, and light
   or dark to match the system. Settings are for taste, not for repairs.
2. **Respect the book.** Out of the box the publisher's typography is shown ("Original").
   Monterrey only takes over what readers need control of: size, margins, theme and page turns.
   Overriding the book's spacing or fonts is an explicit choice.
3. **Follow the system.** Light/dark appearance, the system text size, Bold Text,
   Reduce Motion, Increase Contrast and the reading language all come from the OS or browser
   first. Monterrey's own settings adjust from there.
4. **Few choices, well chosen.** A handful of excellent fonts, not fifty. Text size and margins
   use discrete steps, not free sliders. Presets come before raw numbers.
5. **Progressive disclosure.** The sidebar shows text size, font, margins, theme and page turns.
   Line, character and word spacing, justification, hyphenation and publisher styles live
   behind **Customize**.
6. **Live preview, easy undo.** Every change reflows the page you are looking at, keeps your
   place, and can be undone with **Reset to defaults**.
7. **Remember quietly.** Settings are global and sync across devices (this already works).
   They are stored per book only when the book needs it: comic reading direction and
   fixed-layout zoom.
8. **Adapt to the device.** One page on phones, two pages on landscape tablets and wide
   windows. Margins scale with the screen, so the text block keeps a good shape everywhere.

---

## 2. Default settings

This table is the proposed source of truth for defaults on every client. Today the web and
mobile apps each hard-code their defaults (`web/src/reader/readingSettings.ts`,
`app/lib/data/reading_settings.dart`). Story R2.6 moves them to one shared definition.

| Setting | Today | Proposed default | Why |
|---|---|---|---|
| Theme | Auto (follows app light/dark) | **Auto**, unchanged | Matches the system with no effort. |
| Warmth | Off | **Off** | A taste setting, not a default. |
| Text size | Step 3 of 7 (19 px) | **Start from the system text size**, 11 steps | People who set large text on their device shouldn't have to set it again here. Seven steps is too coarse at large sizes. |
| Font | Literata | **Original** (the book's font), falling back to Literata | Respect the book. Literata stays the default when the book has no font of its own. |
| Publisher styles | Off | **On**, with size, margins and theme still applied | Shows the book as designed. Customize turns it off only when you change spacing. |
| Margins | Step 1 of 4 (24 px gutter) | **Auto**: sized for a 60–75 character measure, with Narrow / Normal / Wide adjusting from there | A fixed gutter is too wide on phones and too narrow on desktops. |
| Line spacing | 1.65 | **The book's own**, or 1.5 when overridden | 1.65 is loose for most serif text. |
| Justification | On | **The book's own** | Some books are set ragged on purpose, such as poetry and code. |
| Hyphenation | On | **On when justified and the language is supported** | Hyphenation without justification only adds noise. |
| Layout | Paged | **Paged** | Unchanged. |
| Two pages | Off (wide-screen option on web) | **Auto**: on in landscape on tablets and in landscape windows ≥ 900 px wide | Matches how books are read on large screens. |
| Page turn | Slide; none with Reduce Motion | **Slide**, and **Fade** with Reduce Motion | Reduce Motion should soften the animation, not remove it. |
| Comic fit | Fit to screen | **Fit to screen**, with double-tap to zoom | Unchanged. |
| Comic layout | Single, with spread as an option | **Auto**: two pages in landscape, spreads detected (R5.2) | No toggling needed when you rotate the device. |
| Comic direction | From ComicInfo, otherwise left to right | **From the book**: ComicInfo, then series metadata, then the language (Japanese → right to left) | Manga should just work. |
| Vertical comics | Manual choice | **Auto for tall strips** (page height > 3 × width) | Webtoons are unreadable as single pages. |

**Changing defaults for existing readers (R2.7):** a reader who never touched a setting gets
the new default. Any setting someone changed themselves is kept.

---

## 3. Epics and stories

### R1 Settings sidebar ("Aa")

Today, settings open as a bottom sheet on mobile and as a dialog docked at the bottom on the
web. Both cover part of the page, and the order of controls was decided before these
principles.

**R1.1 — Settings sidebar on large screens (P0, M)**
As a reader on a tablet or laptop, I want reading settings in a sidebar so I can see the
whole page change while I adjust it.
- [ ] On iPad and Android tablets in landscape, and in web windows ≥ 1000 px wide, **Aa** opens
  a sidebar about 340 px wide on the right. The page reflows into the remaining space rather
  than being covered. On phones and portrait tablets it stays a bottom sheet with the same
  contents.
- [ ] The page keeps the passage you were reading in view while the sidebar opens, closes or
  changes settings (see R3.3).
- [ ] **Aa** or the `A` key toggles the sidebar, and `Esc` closes it. Focus moves into the
  sidebar on open and returns to **Aa** on close. Swiping it to the edge closes it on touch screens.
- [ ] The sidebar follows the page theme, as the sheet already does, and respects Reduce Motion.

**R1.2 — Sidebar contents and order (P0, S)**
- [ ] Top to bottom:
  1. **Text size**: a "A − ● ● ● + A" stepper.
  2. **Font**: a list where each name is drawn in its own typeface, with "Original" first.
  3. **Margins**: Narrow / Normal / Wide, drawn as icons.
  4. **Theme**: swatches.
  5. **Page turns / Scroll**.
  6. **Customize ›**.
  7. **Reset to defaults**.
- [ ] Each control shows its current value at a glance, without opening anything.
- [ ] Every control has an accessible name and value, for example "Text size, 6 of 11".
- [ ] For comics, the sidebar shows **Layout**, **Reading direction**, **Fit** and
  **Background** instead of the type controls.

**R1.3 — Customize (P1, M)**
- [ ] **Customize** opens a second level inside the sidebar, not a new screen, with: line
  spacing, character spacing, word spacing, justification, hyphenation, **Bold text** and
  **Book's own styles**.
- [ ] Each control has an "Original" or automatic state, and that is the default.
- [ ] Changing a spacing setting turns off **Book's own styles**, and the sidebar explains that in
  one line. Today this is a separate toggle that does nothing on the web (ts-toolkit has no
  publisher-styles switch). The web needs an equivalent.

**R1.4 — Reset to defaults (P0, S)**
- [ ] **Reset to defaults** restores the table in section 2 for type, layout and theme, and
  syncs that to other devices. It asks for confirmation only if more than three settings
  would change.

**R1.5 — Quick text size (P1, S)**
- [ ] Pinch on the page (touch) or Ctrl/⌘ ± (web) changes the text size one step at a time
  without opening the sidebar. A small "Text size 7 of 11" label appears briefly.

### R2 Typography that's right by default

**R2.1 — Text size steps and system size (P0, M)**
As a reader who set large text on my device, I want books to start at that size.
- [ ] 11 steps from about 13 px to 36 px at the default zoom, spaced so each step is visibly
  different. Today there are 7 steps (0.9×–1.68×).
- [ ] The starting step comes from Dynamic Type on iOS, the font scale on Android and the browser
  default font size on the web, until the reader picks a size themselves.
- [ ] Changing the size keeps the current sentence on screen (R3.3).

**R2.2 — Fonts (P0, M)**
- [ ] The list is: **Original**, Literata, Newsreader, Source Serif 4, Atkinson Hyperlegible, and
  **System** (San Francisco on Apple devices, Roboto on Android, the browser's sans-serif on the web).
  Today there are four bundled fonts plus "Book's own", with no System option.
- [ ] "Original" is greyed out, with an explanation, when the book declares no font. Reading
  continues in Literata.
- [ ] Every bundled font has regular, italic, bold and bold italic, including real small caps
  where the family has them. No synthesised bold or italics.
- [ ] A font that doesn't cover the book's script (for example Greek, Cyrillic or CJK) falls back per
  character to a system font, with no missing-glyph boxes. A reference book covers this (R9.1).

**R2.3 — Margins that keep a good measure (P0, M)**
- [ ] **Auto** margins pick the gutter so a line holds about 60–75 characters at the current
  font and size, within minimum and maximum gutters for each device class.
- [ ] Narrow / Normal / Wide shift that target to about 80 / 66 / 55 characters. Today margins
  are four fixed gutters (12/24/40/64 px).
- [ ] Top and bottom margins leave room for the header and footer, so chrome never overlaps text.

**R2.4 — Spacing and justification (P1, S)**
- [ ] Line spacing: Original, then 1.2–2.0 in 0.1 steps. Character and word spacing: Original,
  then 5 steps each. Justification: Original / On / Off.
- [ ] Hyphenation applies only when the text is justified and Readium supports the book's
  language. The control explains why when it's unavailable.

**R2.5 — Bold text (P1, S)**
- [ ] Follows the system Bold Text setting (iOS/Android), with an override in Customize. It uses
  real bold or heavier weights of variable fonts, not faux bold.

**R2.6 — One definition of the defaults (P0, S)**
- [ ] The defaults table lives in one file, generated for Dart and TypeScript like the design
  tokens. Both clients and the server's `DefaultReaderSettings()` agree, and a test fails if they don't.

**R2.7 — Migrate existing readers (P0, S)**
- [ ] Stored settings record which values the reader set themselves. Only untouched values
  move to the new defaults. Synced settings keep last-write-wins (M5).

### R3 Pages that look typeset

**R3.1 — Two-page spreads (P0, M)**
- [ ] With **Auto** layout, two pages show side by side on landscape tablets and in wide windows,
  like an open book, with a centre gutter. One page shows in portrait and on phones.
- [ ] The first page sits on the right when the book's metadata says so, for example a cover or
  title page.

**R3.2 — Clean page breaks (P1, M)**
- [ ] Headings don't end a page. Single lines aren't stranded at the top or bottom where the engine
  allows (CSS `orphans`/`widows`, `break-after: avoid` for headings).
- [ ] Images scale to fit the page without being cut, and keep their aspect ratio. A tap opens
  them full screen with zoom.
- [ ] Wide tables and code blocks scroll sideways inside the page instead of being clipped.

**R3.3 — Keep my place when the layout changes (P0, M)**
As a reader, I never want to lose my place because I rotated the device or changed the font.
- [ ] After a change of size, font, margins, spacing, theme, orientation or window size, the
  sentence at the top of the page before the change is on the page after it. This is checked by an
  automated test on both clients.
- [ ] No flash of unstyled or blank content during the reflow.

**R3.4 — Right-to-left and vertical text (P1, L)**
- [ ] Arabic and Hebrew books page from right to left, with mirrored page-turn gestures. Japanese
  vertical-writing EPUBs (`writing-mode: vertical-rl`) are shown vertically and page right to left.

**R3.5 — Fixed-layout EPUBs (P1, L)**
- [x] Pre-paginated EPUBs, such as picture books, cookbooks and some comics, show page by page
  at the publisher's size, fitted to the screen, as spreads in landscape. They support zoom, and
  the zoom level is remembered per book. Done in backlogv2 F1.2, which lists what's left (the
  app doesn't remember zoom).

### R4 Reading flow and navigation

**R4.1 — Turning pages (P0, S)**
- [ ] Tap zones: the left third goes back, the right third goes forward, and the centre toggles
  the chrome. They mirror for right-to-left books. Swipe works in both directions.
- [ ] Optional: the volume buttons turn pages on Android (off by default).
- [ ] Page turns: Slide (default), Fade, or None. Reduce Motion switches Slide to Fade.

**R4.2 — Chrome that stays out of the way (P0, S)**
- [ ] The header and footer hide when you start reading and come back with a centre tap. They
  never cover text (R2.3).
- [ ] The footer shows one of: page X of Y, time left in chapter, time left in book, or %. Tapping
  the footer cycles through them, and the choice is remembered.

**R4.3 — Back to where you were (P0, S)**
- [ ] After jumping (contents, search result, link, footnote or scrubber), a "Back to page 45"
  pill appears for a few seconds and stays reachable from the chrome until you turn pages
  normally.

**R4.4 — Footnotes in place (P0, M)**
- [ ] EPUB 3 footnotes (`epub:type="noteref"`) and common EPUB 2 patterns open in a popover with
  the note text, without leaving the page. "Go to note" is available for long notes. Today this
  isn't implemented, so links jump away from the page.

**R4.5 — Bookmarks (P0, S)**
- [ ] A bookmark button in the header, a corner indicator on bookmarked pages, and a Bookmarks
  tab next to Contents and Notes. Bookmarks sync like highlights. Today there are none.

**R4.6 — Contents that shows where you are (P1, S)**
- [ ] The Contents list highlights the current chapter, shows nested sections collapsed under
  their parent, and shows each chapter's page number for the current layout.

**R4.7 — Look up words (P2, M)**
- [x] The selection menu offers the system **Look Up** or **Define** on iOS, Android and macOS,
  plus **Search in book** and **Copy**. Done in backlogv2 F6.2, which lists what's left (the
  desktop app; Android and the web use Wiktionary).

### R5 Comics and manga

**R5.1 — Fit and zoom (P0, S)**
- [ ] Fit: Screen (default), Width (scroll within a tall page) or Height. Double-tap zooms to
  2.5× at the tapped point, and pinch zooms freely. Zoom resets on page turn.

**R5.2 — Smart spreads (P0, M)**
- [ ] In two-page mode, a page that is already a double-page spread (wider than tall) is shown
  alone across the whole width, and pairing restarts after it so later pages stay aligned.
- [ ] The cover is shown alone.

**R5.3 — Direction from the book (P0, S)**
- [ ] Reading direction comes from ComicInfo `Manga=YesAndRightToLeft`, then the series, then
  the language. It's stored per book when changed. Tap zones and swipes mirror for right to left.

**R5.4 — CBR and CB7 support (P0, M)**
- [ ] The server reads RAR and 7z comic archives as well as ZIP, including solid RAR5 archives.
  Pages are extracted on demand and cached like CBZ pages. RAR is done (backlogv2 V1.4); 7z
  isn't yet.

**R5.5 — Background and borders (P1, S)**
- [ ] Background: Auto (black in dark mode, the paper colour in light), Black, White, or Paper.
- [ ] Optional: trim white borders on pages (off by default).

**R5.6 — Vertical strips (P1, S)**
- [ ] Books whose pages are mostly taller than 3:1 open in vertical scrolling automatically,
  with no gaps between strips and smooth momentum scrolling.

**R5.7 — Panel by panel (P2, L)**
- [ ] An optional guided mode zooms panel by panel on phones, using panel detection on the
  server. It falls back to page view when detection isn't confident.

### R6 Opening and resuming books

**R6.1 — Fast to open (P0, M)**
- [ ] A downloaded EPUB opens to the right page in under 1 s, and a streamed comic shows its
  first page in under 1.5 s on the LAN. These are measured on the iPad Air and a mid-range
  Android phone and recorded in CI where possible.

**R6.2 — Exact resume (P0, S)**
- [ ] Reopening a book lands on the same sentence, not just the same chapter, on the same
  device and on another device (the M3 Locators). This holds after the font or size changed in
  between (R3.3).

### R7 Accessibility

**R7.1 — Screen readers (P0, M)**
- [ ] VoiceOver and TalkBack read the book continuously, turning pages automatically. Every
  sidebar control is announced with its value. This is the open item from M5 (S5.7.2).

**R7.2 — Large text in the chrome (P0, S)**
- [ ] The reader's header, footer and sidebar work at 200% system text size without clipping
  or overlap. This was checked for the library and detail pages in M5, but not for the reader.

**R7.3 — Dyslexia-friendly reading (P1, S)**
- [ ] A short "Easier to read" preset in Customize sets Atkinson Hyperlegible, wider spacing and
  no justification in one tap, and can be undone with Reset.

### R8 Performance and polish

**R8.1 — Smooth page turns (P0, M)**
- [ ] Page turns run at 60 fps (p95 frame time ≤ 16.7 ms) on the iPad Air and a mid-range Android
  phone, in a release build. This carries over S2.0.1 from plan.md.

**R8.2 — Settings changes feel instant (P0, S)**
- [ ] A change in the sidebar shows on the page within 150 ms for size, theme and margins. Heavier
  reflows such as font and spacing show a brief, quiet progress state instead of a frozen page.

**R8.3 — Memory and battery (P1, M)**
- [ ] Large comics (500+ pages) and long EPUBs (5,000+ positions) can be read for 30 minutes
  without memory growing past a set budget. Reading with the screen on uses no more battery than
  Apple Books does for the same book. This is measured, not assumed.

### R9 Quality gates

**R9.1 — Reference library (P0, M)**
- [ ] `tools/sample-library` gains a set of difficult books:
  - footnotes, poetry, tables and code;
  - images and fixed layout;
  - right-to-left and vertical Japanese;
  - Greek and Cyrillic;
  - a manga CBZ with spreads, a CBR and a webtoon.
- [ ] Each book has a short note on what to look for.

**R9.2 — Visual checks across settings (P1, M)**
- [ ] An automated run opens each reference book with a matrix of settings: three sizes, all fonts,
  three margins, and light and dark themes. It captures screenshots and compares them with approved
  ones, on the web (Playwright) and Flutter (goldens or integration tests).

**R9.3 — Defaults review (P0, S)**
- [ ] Before release, three people read for 20 minutes each on a phone, a tablet and a laptop
  without opening settings, and note anything they wanted to change. Any change wanted by two or
  more people becomes a default change.

### R10 Server storage

**R10.1 — Books in S3-compatible storage (P2, L)**
- [ ] A library or Uploads can live in a bucket (`s3://bucket/prefix`) instead of a folder, so a
  small VPS disk holds only the database, covers and a capped page cache. The design, costs and
  five-step plan are in [docs/adr/0006-s3-storage.md](../adr/0006-s3-storage.md) (proposed,
  not built). Parked in December 2026 in favour of serving from home; worth picking up if the
  server moves back to a VPS. Its steps 1 and 3 (an archive cache for comics and a cap on the
  resized page cache) help on local disk too.

---

## 4. Suggested order

1. **The sidebar and defaults:** R1.1, R1.2, R1.4, R2.1, R2.3, R2.6, R2.7, R3.3. This is the
   visible "like Apple" step, and R3.3 makes the live preview trustworthy.
2. **Book fidelity:** R2.2 (Original font and publisher styles), R3.1, R4.4, R4.5, R4.3.
3. **Comics:** R5.4 (CBR, since part of the library is invisible today), R5.2, R5.3, R5.1.
4. **Accessibility and performance:** R7.1, R7.2, R8.1, R8.2, R6.1.
5. **Everything else:** in priority order, with R9.1 growing alongside each story that needs a
   new test book.

## 5. Open questions

- **Original by default.** Some EPUBs have poor publisher CSS (tiny fixed font sizes, heavy margins).
  Should Monterrey detect those and fall back to its own typography automatically, or always
  respect the book and rely on Customize? The proposal is to respect the book, with a short list of
  known-bad patterns normalised (fixed px font sizes, `text-align: justify` on code).
- **System font.** On the web, "System" means different fonts on different machines, so positions
  and page counts can differ between your devices. Is that acceptable, given that Locators keep
  the exact place either way?
- **Two-page threshold.** Settled (December 2026): orientation and width together, landscape and
  at least 900 px, so every iPad held sideways (1,080–1,366 points) gets two pages.
