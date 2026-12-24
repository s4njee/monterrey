# Handoff: "Paper" Ebook Reader (Tablet)

## Overview
A warm, prose-first ebook reader for tablets (portrait). Three screens: **Library**, **Book Detail**, **Reading View**. Two themes share one layout: **Paper (day)** and **Paper · Night** (lamplight palette).

In `Reader Mockups.dc.html`, the relevant options are:
- **1a — Paper** (day theme)
- **2a — Paper · Night** (night theme)

- **3a — Notes** (every book's notes, one book's notes, sharing a quote)
- **3b — Phone** (the three screens below 600 points)

Options 1b and 1c are unchosen explorations; ignore them except for the **reading settings sheet in 1b**, which is the reference for the theme/typography picker (see Interactions).

## About the Design Files
The files in this bundle are **design references created in HTML** — static mockups showing intended look, not production code. Recreate them in the target codebase's environment (SwiftUI, React Native, Kotlin/Compose, web, etc.) using its established patterns. If no codebase exists, choose the most appropriate framework (for a tablet reading app, native SwiftUI/Compose or React Native are good fits).

Open `Reader Mockups.dc.html` in a browser to view (it needs `support.js` beside it and an internet connection for Google Fonts).

## Fidelity
**High-fidelity.** Colors, type, spacing and radii are final. Recreate pixel-accurately. Mock frames are 660×880 px (3:4, iPad portrait at ~0.8 scale); treat values as points and scale proportionally to the real device, keeping the reading measure (~65–75 characters per line).

---

## Screens

All screens: full-bleed background, status bar row at top (`padding: 14px 28px 0`, DM Sans 500 12px, muted color). Device corner radius in mocks is 26px (frame only — not part of the UI).

### 1. Library
**Purpose:** See current book, resume it, browse the shelf.

Layout (vertical stack, horizontal page padding 40px):
1. **Header row** (`padding-top: 28px`, space-between, align end)
   - Title "Library" — Literata 500, 40px/1, letter-spacing −0.01em, ink.
   - Right: two 40×40 circles, gap 10px. Search button (1px border `line-strong`, magnifier icon). Avatar (filled ink, initial "A" in DM Sans 600 14px, bg-colored text).
2. **Tabs** (`margin-top: 22px`, gap 24px, DM Sans 500 14px, bottom border 1px `line`)
   - "Reading" (active: ink color, 2px accent underline, 12px bottom padding) · "Want to read" · "Finished" · "Collections" (inactive: `text-tertiary`).
3. **Continue-reading card** (`margin-top: 28px`, padding 22px, radius 18px, bg `surface`, flex row gap 22px, centered)
   - Cover 110×162, radius 4/8/8/4 (spine side tighter), inset left spine shadow `inset 4px 0 0 rgba(0,0,0,.18)`, drop shadow `0 8px 18px rgba(60,30,10,.25)`.
   - Text column (gap 6px):
     - Eyebrow "CONTINUE READING" — DM Sans 600 11px, letter-spacing .12em, uppercase, accent.
     - Title "Middlemarch" — Literata 500 26px/1.15.
     - Meta "Book II · Chapter 11 · 23 min left in chapter" — DM Sans 400 14px, `text-secondary`.
     - Progress row (margin-top 10px): 4px track (`track`, radius 2) with accent fill at 34%, then "34%" DM Sans 500 12px.
4. **Shelf header** (`padding-top: 30px`, space-between, baseline): "On your shelf" Literata 500 20px; sort control "Recent ▾" DM Sans 500 13px `text-tertiary`.
5. **Cover grid** (`padding: 16px 52px 0`, 4 columns, gap 18px row / 24px column)
   - Each item: cover (aspect 2:3, radius 3/6/6/3, inset spine `inset 3px 0 0 rgba(0,0,0,.15)`, shadow `0 4px 10px rgba(60,30,10,.15)`) + 3px progress line below (gap 8px), fill `progress-soft`.
   - Grid scrolls; the last row may be partially visible.

**Placeholder covers:** typographic blocks (title Literata 500 13px top-left, author DM Sans 8px uppercase .1em bottom-left, 10px padding). Replace with real cover art; keep radius, spine inset and shadow.

### 2. Book Detail
**Purpose:** Book info, resume, browse contents.

1. Nav row (`padding: 20px 32px 0`): "‹ Library" left, "•••" overflow right — DM Sans 500 14px `text-secondary`.
2. **Hero** (`padding: 28px 40px 0`, flex row gap 30px)
   - Cover 190×284, radius 4/10/10/4, inset spine 6px, shadow `0 18px 36px rgba(60,30,10,.3)`.
   - Info column (padding-top 6px, gap 10px):
     - Title — Literata 500 36px/1.05, −0.01em.
     - Subtitle "A Study of Provincial Life" — Literata italic 400 18px, `text-secondary`.
     - "George Eliot · 1871" — DM Sans 400 15px, `text-secondary`.
     - Stats row (margin-top 10px, gap 18px): value DM Sans 600 16px ink over label DM Sans 400 13px `text-tertiary` — "880 pages", "14h 20m left", "12 highlights".
     - Buttons (margin-top 16px, gap 10px), pill radius 24px, padding 13px 24px:
       - Primary "Continue · 34%" — bg accent, text `on-accent`, DM Sans 600 15px.
       - Secondary "Notes" — 1px border `line-button`, DM Sans 500 15px, padding 13px 18px.
3. **Description** (`padding: 34px 40px 0`) — Literata 400 16px/1.6, `text-body`, `text-wrap: pretty`.
4. **Contents** — eyebrow "CONTENTS" (`padding-top: 30px`, DM Sans 600 11px .12em uppercase `text-tertiary`), then list rows: padding 14px 0, 1px bottom border `line`, left Literata 400 16px, right DM Sans 400 13px `text-tertiary`.
   - Rows: Prelude / Read · Book I · Miss Brooke / Read · Book II · Old and Young / Ch. 11 · now · Book III · Waiting for Death / 58 pp. · Book IV · Three Love Problems / 96 pp.

### 3. Reading View
**Purpose:** Read. Chrome is minimal and muted.

1. Top bar (`padding: 16px 32px 0`, space-between): "‹" back · book title in Literata italic 14px · "Aa" (Literata 500 16px, opens settings). All `text-tertiary`. Should auto-hide on scroll/page turn and reappear on center tap.
2. **Text column** (`padding: 52px 76px 0`, flex 1)
   - Chapter label "CHAPTER XI" — DM Sans 600 11px, .16em, uppercase, accent, 10px below.
   - Body — Literata 400 19px/1.65, ink, justified, `hyphens: auto`, `text-wrap: pretty`. Paragraph spacing 1em on first; subsequent paragraphs use 1.4em first-line indent.
   - **Drop cap** on chapter opening: Literata 500 62px/0.85, floated left, margin 6px 8px 0 0, color `drop-cap`.
   - **Highlight:** background `highlight`, with `box-shadow: 0 0 0 2px <highlight>` and radius 2px to pad edges.
3. **Footer** (`padding: 0 40px 30px`, gap 10px)
   - Scrubber: 3px track `line`, fill `progress-soft` to current %, 11px accent thumb.
   - Row: "Page 301 of 880" left, "18 min left in chapter" right — DM Sans 400 12px `text-faint`.

### 4. Notes (3a)
**Purpose:** Find, read and share highlights and notes from every book.

1. Header: "Notes" as the Library's title. Right: "Export all" (secondary pill), then "•••" for the other exports. The web has the menu's choices as buttons.
2. Tools (`margin-top: 22px`, gap 12px): search, book and tag in fields with bg `surface`, radius 14px, padding 11px 16px. On a phone the search has a row to itself. The app has books and tags as chips.
3. Colours: pills with a 10px dot, padding 6px 12px, DM Sans 500 12px. The chosen one has bg `accent` at 12% and `accent` text. A colour shows the reader's own name for it.
4. A switch for past highlights in the library, off at first.
5. Each book: title Literata 500 20px, author DM Sans 13px `text-secondary`, then an eyebrow for each chapter, and "Page notes" last.
6. Each highlight: a 4px bar in its colour at the start, 14px from the text; quote Literata 400 16px/1.5; note DM Sans 14px; tags DM Sans 500 12px `accent`; page DM Sans 13px `text-tertiary`, with Share at the end; 1px `line` below. An underlined one has a 2px line under the quote. A page note has no bar.
   Bars: paper `#E6C796`, rose `#E9AD9D`, sage `#B9CB8C`, lavender `#CCB2DF`, by day and night.
7. One book's notes open over the page, as a sheet with radius 22px. Tapping a note goes to its passage.
8. Share quote: the picture first (1080 pixels wide, at least square: quote, a short `accent` rule, title, author), then "Share picture" and "Share text".

### 5. On a phone (3b)
Below 600 points the page gutters are 20px, the shelf has three covers in a row, tabs scroll sideways, and the detail page is one column with the cover above the title. Type sizes stay the same. "From your highlights" shows only when it's turned on: cards 250px wide or more, radius 14px, 1px `line`, scrolling sideways.

---

## Interactions & Behavior
- **Library:** tap continue card or cover → Book Detail (or straight into Reading View for in-progress books — product decision). Tabs filter the shelf. "Recent ▾" opens sort menu (Recent, Title, Author, Progress).
- **Book Detail:** "Continue" → Reading View at last position. "Notes" → that book's notes (3a). Contents row → jump to chapter.
- **Reading View:**
  - Tap right/left third or swipe → next/prev page (page-curl or slide, ~250ms ease-out). Center tap toggles chrome (fade 200ms).
  - Drag scrubber to seek; show a page/chapter tooltip while dragging.
  - Long-press text → selection with Highlight / Note / Copy menu.
  - "Aa" opens the **reading settings sheet** — see option **1b, screen 3** for layout: theme swatches (Paper, Sepia, Dusk, Night), warmth slider, text-size stepper, font picker, Page turns / Scroll toggle. Restyle it with the active Paper/Night tokens.
- **Theme:** Paper ↔ Night switch applies app-wide. Suggested: follow system appearance by default, with a manual override in settings. Crossfade 300ms.
- Pressed states: buttons darken ~8% (day) / lighten ~8% (night); list rows get a `surface` background on press.

## State Management
- `books[]`: id, title, subtitle, author, year, coverUrl, pageCount, progress (0–1), currentLocation (CFI/offset), status (reading | want | finished), lastOpenedAt, highlights[].
- `library.activeTab`, `library.sort`.
- `reader.location`, `reader.chromeVisible`, `reader.settings` { theme, fontFamily, fontSize, warmth, layout: paged|scroll }.
- Derived: time left in chapter/book (from words remaining ÷ user reading speed), page X of Y.
- Persist progress and settings locally; sync if accounts exist.

## Design Tokens

| Token | Paper (day) | Paper · Night |
|---|---|---|
| `bg` | `#F5EEE1` | `#1E1611` |
| `surface` (cards) | `#EDE3D1` | `#2A1F17` |
| `ink` (primary text) | `#3B2A1E` | `#ECDCC0` |
| `text-body` (long description) | `#4D3A2C` | `#D9C4A0` |
| `text-secondary` | `#7A6553` | `#A08A6C` |
| `text-tertiary` | `#9A8571` | `#8A7458` |
| `text-faint` (reader chrome/status) | `#A8957F` | `#6E5C46` |
| `line` (dividers, tracks) | `#E6DAC6` | `#3A2C21` |
| `line-strong` (icon button border) | `#E0D4BF` | `rgba(236,220,192,.18)` |
| `line-button` (secondary button) | `#D8C8AD` | `#4A3A2C` |
| `track` (card progress track) | `#DCCDB4` | `#3E2F23` |
| `accent` | `#B4532A` (terracotta) | `#E0A04A` (amber) |
| `on-accent` | `#FFF8EE` | `#22170E` |
| `progress-soft` | `#C98A5C` | `#C98A3E` |
| `highlight` | `#F0D9B8` | `rgba(224,160,74,.24)` |
| `drop-cap` | `#6B3A2A` | `#C9A46C` |
| shadow (large cover) | `rgba(60,30,10,.30)` | `rgba(0,0,0,.55)` |

Night extra: continue-card cover gets an ambient glow `0 0 40px rgba(224,160,74,.2)`.

**Typography**
- Literata (Google Fonts; optical sizes 7–72, weights 400/500/600, italic 400) — titles and reading text.
- DM Sans (400/500/600) — UI, labels, metadata.
- Scale: 40 (screen title) · 36 (detail title) · 26 (card title) · 20 (section) · 19 (reading body) · 18 (subtitle) · 16 (description/list) · 15/14/13/12/11 (UI). Eyebrows: 11px, 600, uppercase, .12–.16em.

**Spacing:** page gutters 40px (library/detail), 76px (reading text), 32px (nav rows). Common gaps: 6, 8, 10, 12, 18, 22, 24, 28, 30px.

**Radii:** 2 (bars) · 3/6 & 4/8 & 4/10 (covers, spine side smaller) · 18 (card) · 20 (icon buttons, circular) · 24 (pill buttons).

## Assets
- No image assets. Covers are typographic placeholders — use real cover art.
- Icons (search, back chevron, overflow) are placeholders in the mock; use the codebase's icon set.
- Sample text is from *Middlemarch* (George Eliot, public domain).

## Files
- `Reader Mockups.dc.html` — all mockups. Paper = option **1a**, Paper · Night = option **2a**, settings sheet reference = option **1b** (third screen), Notes = option **3a**, phone = option **3b**. Open in a browser.
- `support.js` — runtime needed to open the HTML file. Not part of the design.
