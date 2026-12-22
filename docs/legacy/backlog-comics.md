# Monterrey backlog: the Marvel comics, browsed by decade

> **Archived 15 December 2026.** Kept for its history and evidence. Open work moved to the
> single [backlog.md](../../backlog.md), which cites these story ids. Links were updated for the move; the
> text is otherwise unchanged.

Goal: serve the Marvel collection in `/mnt/media/comics` from Monterrey on the home server, and let you
pick a decade (1940s, 1950s … 2010s) on the web and in the iOS app, then read that decade's
comics in publication order or by series.

Reader-quality stories for comics (fit, zoom, spreads, CBR) stay in [backlog.md](backlog.md)
R5, and server work in [backlogv2.md](backlogv2.md). This file only points to them where the
Marvel collection depends on them.

- **Priority:** P0 is needed to browse by decade at all, P1 should follow soon after, and P2 is
  nice to have.
- **Size:** S is under a day, M is a few days, and L is a week or more.
- **IDs:** `C` is comics.
- **"Today"** notes describe the code and the folder as of 2026-12-04.

---

## The collection today

Measured on the home server on 2026-12-04:

| Folder | What's there | Size |
|---|---|---|
| `Marvel/` | 5,761 series folders, 12,129 archives (12,125 CBZ, 4 CBR). Pages are AVIF. | 489 GB |
| `Complete Marvel Comics Chronology Part 01–04` (1939–1979) | About 10,950 comics: 5,269 CBR and 5,675 CBZ, plus some JPG, MP3 and 183 PDF extras | 227 GB |
| `Complete Marvel Comics Chronology Part 05–17` (1980–2019) | 27,122 empty (0-byte) placeholders, whose comics were moved into `Marvel/`, plus some videos, PDFs and HTML | 12 GB |
| `Marvel_Backup/`, `Marvel Omnibus - Part One/Two` | Not part of this backlog (see open questions) | 1.5 TB |

**`Marvel/` and chronology parts 01–04 together are the full set.**

What matters for browsing by decade:

- **Issue dates are in the names.**
  - Chronology files start with the cover year and month: `197406 Amazing Spider-Man v1 133.cbr`.
  - The empty placeholders for 1980–2019 keep these names, so they still say when each comic
    came out.
  - Inside `Marvel/` archives, each issue is a folder with the same kind of name, for example
    `200408 Amazing Spider-Man v1 050 (Sony Pictures Edition)/00.avif`. 81% of sampled
    archives have one.
  - Only 12% of `Marvel/` file names carry a year themselves, such as `(2016)`.
- **No ComicInfo.xml.** 1 archive in 40 sampled has one.
- **Many archives hold more than one issue.**
  - `make_cbz.py` packed each `{Series}/{volume}/` folder into one CBZ, so 29% of sampled
    archives hold several issues.
  - `X-Factor/X-Factor.cbz` holds 92 issues on 2,054 pages and spans two decades.
  - The median archive has 31 pages.
- **Rough size per decade**, counted from the chronology's dated names: 1940s 1,200, 1950s
  3,056, 1960s 1,717, 1970s 4,927, 1980s 5,813, 1990s 9,069, 2000s 8,610, and 2010s at least
  3,631. Many 2010s names have no date, only their folder's year.

What the server can't do yet:

- **CBR:** the server doesn't index CBR, so about half of 1939–1979 is invisible (backlog R5.4).
- **AVIF:**
  - The server reads AVIF pages but can't decode them, so `Marvel/` comics would get no
    covers and no page sizes (and so no spread detection).
  - The web decodes AVIF.
  - The app decodes pages with Flutter and asks the server for pages resized to 1,600 px
    (`pages/{n}?w=1600`). The server can't resize AVIF, so it sends the original, which
    Flutter probably can't show on iOS. This hasn't been checked on the iPad yet.
- **Whole archives only:** one archive is one book, so `X-Factor.cbz` would be a single
  2,054-page book with no single date.
- **PDFs in the chronology:** the 183 PDF extras in the 1970s part would be indexed as books.
- **No decade filter:** the library filters by collection, status and search only. `year` is
  stored, but it's only filled from ComicInfo.xml.

---

## C1 Mount the collection

**C1.1 — A Marvel library on the home server (P0, S)**
- [ ] `compose.override.yaml` on the home server mounts `/mnt/media/comics` read-only, and
  `MONTERREY_LIBRARIES` adds a **Marvel** library. Readers can be limited to it, as with other
  libraries.
- [x] `deploy.md` shows the mount and the library settings for it.
- Waiting on: redeploying the home server, which also brings its database from schema 4 to 7 (checked
  on a copy).

**C1.2 — One library from several folders (P0, S)**
- [x] A library can name several folders, separated by `;`:
  `Marvel=/comics/Marvel;/comics/Complete Marvel Comics Chronology Part 01 (1939-1949);…`.
  Book paths are relative to the folder that holds them all. If any folder is missing (an
  unmounted drive), the scan stops and nothing is marked missing.

**C1.3 — Comics-only libraries (P1, S)**
- [x] `MONTERREY_COMIC_LIBRARIES=Marvel` indexes comic archives only, so the chronology's
  PDFs, MP3s and JPGs aren't listed as books.
- [x] Empty (0-byte) files are skipped quietly, in every library.

**C1.4 — CBR (P0, M)**
- [x] Backlog R5.4: the server reads RAR 4 and RAR 5 archives, solid or not, with
  `nwaples/rardecode`. An archive is ZIP or RAR by its first bytes: in a sample of the
  chronology, 14 of 183 `.cbr` files were ZIPs and 1 of 217 `.cbz` files a RAR.
- [x] The app downloads comics with `?as=cbz`, which repacks a CBR as a ZIP as it's sent, so
  its reader needs no RAR support.
- [x] Checked on 260 CBRs from 1939–1949: all read, with covers and page sizes.

**C1.5 — AVIF covers and page sizes (P0, M)**
- [x] The server reads AVIF page sizes from the `ispe` box in the first 64 KB of a page,
  without decoding, so spreads are detected as for JPEG. They matched libavif on all 704
  pages sampled from 40 archives.
- [x] The server decodes AVIF with `gen2brain/avif` (libavif built to WASM, run by wazero),
  so it stays one static binary. A page takes about 250 ms, and at most 4 decode at once,
  since each needs about 100 MB. Covers are made from AVIF first pages.
- [x] Resized pages (`?w=`) of AVIF comics are always JPEG, so the app streams them without
  decoding AVIF itself. The web gets the original AVIF.
- [x] Downloads with `?as=cbz` turn AVIF pages into JPEG as they're sent, about 0.75 s a
  page, so a 603-page volume took 7.5 minutes. One book per issue (C2.1) makes this
  shorter.
- [ ] Checked on the iPad Air: AVIF comics show, both streamed and downloaded.

**C1.6 — A scan this size (P1, M)**
- [x] The first scan reads each archive's directory, every page's size and its cover. On
  the home server, 1,538 of the comics (58 GB) took 3 minutes with no failures, so the whole set should
  take under an hour. Each uncached page costs a seek (25–50 ms on the raid).
- [x] Later scans skip unchanged archives (as before, by size and modification time).
- [x] The admin page shows a running scan's progress, "Scanning: read 300 of 23,000", and
  refreshes until it's done.
- [x] `deploy.md` notes the expected database and cover sizes (about 250 MB and 4 GB). To be
  measured again after the full scan.

## C2 Know each issue and its date

**C2.1 — One book per issue (P0, L)**
- [x] When an archive holds several issue folders, each issue becomes its own book.
  - Its pages are the images in that folder.
  - Its cover is the folder's first page.
  - Its title, series and number come from the folder's name.
- [x] Progress, highlights and downloads work per issue.
- [x] The app downloads only that issue's pages, not the whole archive: an issue's file is
  always a CBZ of its own pages.
- [x] Archives with one issue, or with no dated folders, stay one book.
- Not done: checked on the iPad.

**C2.2 — Publication date from names (P0, M)**
- [x] Each comic gets a cover year and month, from the first of:
  1. ComicInfo.xml `Year` and `Month`;
  2. a `YYYYMM ` prefix on the issue folder or file name;
  3. the matching chronology placeholder's name or year folder, such as `Part 12 (2014)`;
  4. a `(YYYY)` in the file name;
  5. the series' other issues, by issue number.

  Anything still without a date is **Undated**.
- [x] Series, volume and issue number come from names such as `Tales to Astonish v2 008`.
  Tags in brackets (`(Digital)`, `[theCMC]`, `fc only`) are dropped from titles.
- [x] The rules and their cases are shared between the server's tests and a spec in `design/`,
  as for `design/lookup.json`.
- [x] Target: at least 90% of issues dated. The admin page lists undated ones.
  Surveyed on the home server's whole set (archive directories only): 30,333 comics, 2,205 duplicates,
  97.1% of the 28,128 listed are dated. Most of the 813 undated are whole-series archives
  without dated folders, such as `Marvel/Age of Ultron/Age of Ultron.cbz`.

**C2.3 — Duplicates (P2, M)**
- [x] When the same issue (series, volume, number and date) is in both `Marvel/` and the
  chronology, it's listed once, preferring the copy with more pages, then the larger file.

## C3 Browse by decade

**C3.1 — Decades in the API (P0, S)**
- [x] `GET /api/books` takes `decade=1960` (and `decade=undated`), and `sort=published`
  (cover date, then series and issue).
- [x] A library's decades and their counts come from `GET /api/libraries/{id}/decades`, which
  gives only decades with comics in them.
- [x] OpenAPI is updated and checked against the routes.

  Done 7 December 2026. The counts are `GET /api/books/decades`, scoped like the list (`library`,
  `status`, `collection`), since the web's library page has no library picker. The list also
  takes `year` and `sort=grouped` (by series, each in issue order). The desktop's local API
  answers the same (backlog-desktop PAR-1).

**C3.2 — Decades on the web (P0, M)**
- [x] A library with dated comics shows a row of decades above the grid, each with its count:
  **1940s · 1,200**. Choosing one shows that decade's comics.
- [x] Within a decade, the comics can be shown:
  - **In order:** by cover date, as published, which is the chronology's reading order;
  - **By series:** grouped, each series showing its issues from that decade.
- [x] Year chips (1960 … 1969) jump within the decade.
- [x] The decade is in the URL (`?decade=1960`), so Back and links return to it.

  Done 7 December 2026 (`web/src/components/DecadeRow.tsx`), and on the desktop. A year chip
  shows that year's comics rather than scrolling, since the grid loads a page at a time. Not yet
  checked on the home server's Marvel library.

**C3.3 — Decades in the iOS app (P0, M)**
- [ ] The same decade row in the app's library on iPad and iPhone, with In order and By series
  and the same jumps.
- [ ] The app remembers the last decade per library.
- [ ] It loads a page at a time and keeps scrolling smooth through about 9,000 comics in the
  1990s.
- [ ] Checked on the iPad Air (M2) through the Mac.

**C3.4 — Reading on through a decade (P1, S)**
- [ ] At the end of an issue, the reader offers the next comic in the order it was opened from:
  the next by cover date, or the series' next issue.

**C3.5 — Decade in search results (P2, S)**
- [x] Search results show each comic's cover month and year, such as **Jun 1974**.
- [ ] A decade chip narrows search to that decade.

---

## Suggested order

1. **Visible:** C1.1 and C1.2, then C1.4 (CBR) and C1.5 (AVIF), so the whole set shows with
   covers.
2. **Dated:** C2.2, then C2.1, since multi-issue archives span decades.
3. **Browse:** C3.1, then C3.2 and C3.3 together.
4. **Polish:** C1.3, C1.6, C3.4, C2.3 and C3.5.

## Open questions

- Should `Marvel_Backup/` (931 GB) and the Marvel Omnibus (641 GB) be in the library? Are they
  copies of `Marvel/`, or do they hold issues it lacks?
- Should a decade open In order or By series?
- Should the decade row apply only to the Marvel library or to any library with dated comics?
  The draft above shows it for any library where most comics have dates.
- Should a reprint (such as the 2004 Sony edition of a 1967 issue) sit under its own date or
  the original's? The names give only the reprint's date.
