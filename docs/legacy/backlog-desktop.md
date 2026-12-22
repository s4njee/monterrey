# Monterrey Desktop: parity with the app, and a full standalone reader

> **Archived 15 December 2026.** Kept for its history and evidence. Open work moved to the
> single [backlog.md](../../backlog.md), which cites these story ids. Links were updated for the move; the
> text is otherwise unchanged.

Two goals for [Monterrey Desktop](../../desktop/README.md):

1. **Parity with the Flutter app.** Anything a reader can do with a Monterrey server on the iPad,
   they can do on the desktop.
2. **A full-featured reader on its own.** With no server and no account, the desktop is a
   complete ebook, comic and manga reader: it finds books, keeps a library, and reads every
   common format well.

It includes an epic for a **Manga** landing page: free manga from the major publishers, offered the
way the [Project Gutenberg gallery](../../desktop/README.md#project-gutenberg-gallery) offers free
ebooks.

This backlog sits beside the desktop's others and doesn't repeat them:
- [desktop/backlog.md](desktop/backlog.md): the Linux release.
- [desktop/backlog-prod.md](desktop/backlog-prod.md): production, the Calibre parity matrix, and
  reader and format depth (RDR, PDF, CMX, LIB, TTS, DICT and so on).
- [desktop/backlog-desktop.md](desktop/backlog-desktop.md): appearance, settings and typography.

Where a story here depends on one of theirs, it says so. P0 comes first, P1 next and P2 later.
S is under a day, M a few days, and L a week or more.

## Where things stand

Checked on 2026-12-07 against the working tree, and by running both clients against one server
(PAR-7). The desktop shares the web reader, so most reading features arrive on both at once. The
gaps are around it.

| Area | Flutter app | Desktop | Gap |
|---|---|---|---|
| Server sign-in, discovery (mDNS) | Yes | Yes | — |
| Server books, downloads, offline reading | Yes | Yes, through the download queue (PAR-3) | — |
| Sync of progress, status, highlights, collections, reading settings | Yes | Yes (`core/src/server.rs`) | — |
| EPUB, fixed-layout EPUB, PDF, CBZ, CBR | Yes | Yes, plus CB7, CBT and image folders | — |
| Two-page spreads | Yes, with the web's rules (`design/spreads.json`) | Yes, shared reader | — |
| Server comics after [backlog-comics](backlog-comics.md) C1–C2 (CBR, AVIF, one book per issue) | Yes (`?as=cbz`, resized JPEG pages) | Yes: an issue downloads as its own CBZ, and AVIF is decoded in bounded steps (CMX-6) | — |
| Browse comics by decade, cover month ([backlog-comics](backlog-comics.md) C3) | Planned (C3.3); details show the year only | Yes, with the web (C3.2); "Jun 1974" | App: C3.3 |
| Comic dates and issues for *local* comics | n/a (server does it) | Yes: the server's rules, ported (PAR-1) | — |
| Highlights, notes, search in a book, notes to Markdown | Yes | Yes, shared reader (RDR-3 for export) | — |
| Look up a word | iOS Look Up, Android chooser, Wiktionary | Wiktionary in the browser (RDR-3) | **PAR-5** (system dictionary on macOS) |
| Bookmarks | Local only, with page notes (`reading_marks.dart`) | Local only (RDR-2) | **PAR-4** (sync both, with V1.6) |
| Change password, devices | Change password page; no devices list | Yes, on the Server page (PAR-2) | App: devices list |
| Invite links, "Update Monterrey", two-factor, single sign-on (V1.8, V1.10, F4.1, F4.2) | Planned | Planned | **PAR-2** |
| Home and away server addresses | Yes, at connect and in Settings (A1.3) | Yes, on the Server page (PAR-3) | — |
| Download manager (queue, next in series, storage limit) | Yes: a background queue that resumes after a restart, next 3 in series, a storage limit (A1.6) | Yes: a queue that resumes after a restart, next 3 in series, a storage limit (PAR-3) | — |
| Footnote popovers | Planned (A1.5) | Planned in the shared reader | **PAR-4** |
| Read aloud | Planned (F6.1) | Planned (TTS-1) | **PAR-6** |
| Free books to discover | None | Project Gutenberg gallery, Manga page (MNG-2), OPDS catalogs (SA-1) | **MNG-3**; streaming and Kavita in [backlog-kavita](backlog-kavita.md) |
| More than one server (F8.3) | Planned | One server | Not yet a story |

---

## Epic PAR — Parity with the Flutter app

**PAR-1 — Comic dates, issues and decades on the desktop (P0, L)**
The server now splits archives of several issues into one book per issue and dates every comic
from its names ([backlog-comics](backlog-comics.md) C2.1, C2.2). C3 will add decades to the web
and the app. The desktop needs the same for server libraries and for its own folders.
- [x] Comic cards and details show the cover month and year ("Jun 1974") from the server's new
  `month` and `year`.

  The library grid shows covers only, so the month is on the book details, the cover's hover
  title and search results (`web/src/bookDates.ts`).
- [x] Server libraries: the decade row, In order and By series, and year jumps work in the
  desktop as on the web (C3.2), from the same API (C3.1).

  Server books are listed through the local API with their `year` and `month`, so the same row
  works on them. Checked signed in to a server with dated comics (PAR-7).
- [x] Local comics are dated by the same rules, in a Rust port tested against
  `design/comic-names.json` (names and folders), as the Go code is.
  - Sources in order: ComicInfo, a `YYYYMM ` prefix, then the series' nearest dated issue.
  - Placeholder hints apply too, when a local folder holds the chronology.

  Done 7 December 2026: `desktop/core/src/comic_names.rs` and `comic_dates.rs`. Empty comic
  files are read as placeholders, not listed or reported as failures. The pass runs after each
  folder scan. Comics are re-read once, on the first scan after updating (extract version 2).
  Copies of one issue (C2.3) aren't hidden on the desktop yet.
- [x] Local archives that hold several dated issue folders list one book per issue, with their
  own progress, as on the server. Reading opens the issue's pages only.

  CBZ and CBR only, on by default. An issue's id comes from the file's fingerprint and its
  folder, as the server's does, so a local copy of a server archive matches its issues.
- [x] The local API takes `decade`, `sort=published`, and a folder's decades with counts, so the
  shared library page needs no desktop-only code.

  `GET /api/books/decades`, `decade`, `year`, and `sort=published` or `grouped`, as on the server.
- [ ] Checked on a copy of the Marvel set mounted from the home server: same counts per decade as the
  server, within the duplicates the server hides (C2.3).

**PAR-2 — Account on the server (P1, S)**
- [x] Server settings can change the password, as the app's Change password page does. It
  needs the current one, and other devices are signed out.
- [x] Server settings list this account's devices and sessions and can sign one out, as the web
  admin page does.
- [x] An expired or revoked token says so and offers Sign in again, without touching local books.

  Done 7 December 2026: **Password** and **Your devices** on the Server page, through
  `/api/local/server/password` and `/api/local/server/devices`. They reuse the web's password
  form and devices table (`DevicesTable.tsx`). After a change, the desktop signs straight back
  in with the new password, as the app does, and keeps its queue. This computer is signed out
  with Sign out, not from the list. A sign-in the server revokes already showed "Sign in to …
  again" with the address and username filled in. It now has a real-server test with the
  others (`server_sync`), and was checked in the app.
- [ ] The Server page takes an invite link (V1.8) as the app's connect screen will.
- [ ] The desktop sends its version, and a server that answers `426` shows "Update Monterrey"
  (V1.10).
- [ ] When the server adds them, sign-in asks for a two-factor code (F4.1) and can go through
  single sign-on in the system browser (F4.2).

  These three wait on the server: it has no invites, version check, two-factor codes or single
  sign-on yet.

**PAR-3 — Getting to the server, and downloads (P1, M)**
These are the app's own open stories, A1.3 and A1.6. Build them for both clients together.
- [x] Home and away addresses: a LAN URL and a Tailscale or tunnel URL. The desktop uses
  whichever answers `/healthz` first, checks again when the network changes, and shows which
  one is in use.
- [x] A download queue with progress, pause and cancel that survives a restart.
- [x] "Download next 3 in series" and "Remove finished books".
- [x] A storage limit for downloads, removing the oldest finished books first.

  Done 7 December 2026 on the desktop and in the app (A1.3 and A1.6). The away address is
  set at sign-in or under Addresses on the Server page. Sign-in tries home, then away; after
  that both are asked for `/healthz` at once every 5 minutes, after a network error, or when
  this computer's local address changes (a socket trick that sends nothing), and the Server
  page marks the one in use. Downloads join a queue kept in `server.json`. One thread works
  through it into `downloads/.monterrey-<id>.part`, so a pause, a dropped connection or a
  restart carries on with a `Range` request. The book page has Pause, Resume, Cancel, Try
  again and "Download next 3 in series" (later numbers in the same series that aren't
  finished). The Server page lists the queue, the space used, a storage limit, and "Remove
  finished books". Over the limit, finished books go, oldest finished first; unfinished ones
  are never removed. Tested in `core/tests/downloads.rs` against a fake server, and checked
  in the desktop app against a local server with a dead home address and a frozen server.
  The Flutter app does the same with `background_downloader` (see A1.3 and A1.6 in
  `backlogv2.md`), tested in `app/test/downloads_test.dart`.

**PAR-4 — Bookmarks and footnotes everywhere (P1, M · with V1.6, A1.5)**
- [ ] Bookmarks sync through the server (V1.6) between the desktop, the app and the web.
  Local desktop bookmarks (RDR-2) are sent on first sync. Bookmarks on local-only books stay
  local, as now.
- [ ] Footnotes open in a popover over the page in the shared reader, so the desktop and web
  get them at once (backlog R4.4). The app does the same natively.

**PAR-5 — Look up through the system dictionary (P2, S)**
- [ ] On macOS, Look up opens the Dictionary app (`dict://word`), as Look Up does on iOS.
  Windows and Linux keep Wiktionary in the browser. Offline dictionaries stay in DICT-1.
- [ ] The rules in `design/lookup.json` still decide what can be looked up.

**PAR-6 — Read aloud with one design (P1, L · with F6.1, TTS-1)**
- [ ] One spec for read aloud on the app, web and desktop: the sentence being read is
  highlighted, pages turn, and speed, voice and a sleep timer are set the same way.
- [ ] On the desktop, it uses system voices only (Speech Dispatcher on Linux, AVSpeech on macOS,
  SAPI on Windows), so nothing leaves the computer. TTS-1's WebKitGTK feasibility check comes
  first.

**PAR-7 — Keep the matrix true (P0, S, then each release)**
- [x] The table above is checked on each release: installed app and installed desktop, signed in
  to one server, run through the app's main flows.

  The steps are in [desktop/README.md](../../desktop/README.md#checking-parity-with-the-app). First
  run 7 December 2026: a local server from the working tree with the sample books and dated test
  comics, the app's debug build on the Android tablet emulator, and the desktop's release build
  on Linux. Passed:
  - both found the server on the network and signed in;
  - the server, and the desktop signed in to it, gave the same decade counts as the desktop's
    own scan of the same comics (closing PAR-1's server check);
  - an EPUB's place moved from the app to the desktop and back, with Jump in the app;
  - the app showed the EPUB in two-page spreads and read a server comic;
  - the desktop downloaded a book and opened it with the server paused;
  - `server_sync` passed against the same server.

  Found and fixed in the table: the app has local bookmarks and page notes; the app's comic
  details show the year without the month; the desktop has the Manga page. Not covered: iOS,
  highlights made by hand on both, and the installed `.deb` (the release smoke test covers it
  without a server).
- [x] New app stories in [backlogv2.md](backlogv2.md) say whether the desktop gets them through
  the shared reader, needs its own work (a story here), or doesn't apply.

  Every open client story there now ends with a *Desktop:* line, and its intro asks new ones to.
  Desktop parts that had no story here went into PAR-2.

---

## Epic SA — A full standalone reader

These stories fill gaps that [desktop/backlog-prod.md](desktop/backlog-prod.md) leaves open. Its
Calibre-parity items (conversion, editing, devices, full-text search) stay there.

**SA-1 — Catalogs: OPDS and Standard Ebooks (P1, M)**
- [x] Add an OPDS 1.2 or 2.0 catalog by URL, with optional credentials kept in the keychain.
  Browse its shelves, search it (OpenSearch), and download a book into the library, as Read does
  in the Gutenberg gallery. Go ▸ Catalogs and the library's Catalogs link open the page
  (`web/src/pages/CatalogsPage.tsx`); `core/src/opds.rs` fetches and reads every feed, cover
  and book. Atom and JSON feeds, OpenSearch descriptions and URI templates, next and previous
  pages, and related links. EPUB, PDF, CBZ, CBR, CB7 and CBT download, best format first (the
  EPUB 3 with images on Gutenberg); other formats are named but not offered. The user name is
  kept with the catalog and the password in the keychain. It goes only to the catalog's own
  origin, never to a host it links or redirects to, and never over a downgrade to http. Without
  a keychain it lasts until quit, and the page says so. Plain http only on the local network, as
  for a server.
- [x] Built-in suggestions: Project Gutenberg's OPDS feed and Standard Ebooks. Standard Ebooks'
  feeds need a Patrons Circle email as the user name with an empty password (401 without, checked
  9 December 2026); the suggestion fills the address and asks for it. Gutenberg's OpenSearch
  description link is broken (404), so its suggestion carries a search template. Calibre's
  content server, Komga, Kavita and a Monterrey server can be added by address; the page shows
  each one's OPDS address.
- [ ] Comic servers that offer page streaming (OPDS-PSE) can be read without downloading the
  whole archive. Feeds are read with their page-stream links and counts (`Entry.pages`), but the
  reader doesn't use them yet: moved to [backlog-kavita.md](backlog-kavita.md) **OPDS-6**.
- [x] Nothing is fetched until the reader opens a catalog. Offline, saved catalogs show what was
  last loaded: the last 400 pages of each catalog are kept in the cache, with covers in the cover
  cache, and the page says when the copy is from.
- Done 9 December 2026. Checked in the desktop app (Linux, debug build) with Project Gutenberg
  (browse, search, a book's page with its cover, download and read) and a local Monterrey
  server's `/opds/v1/` (a refused sign-in, then signed in, covers and a download over Basic
  authentication, offline after the server stopped, and the password asked for again after a
  restart without a keychain). 11 core tests in `core/src/opds/tests.rs`, including a local HTTP
  server for sign-in, redirects to another origin, downloads and offline copies. Not checked
  against Kavita, Komga or Calibre themselves (OPDS-1, OPDS-2), and Calibre's digest sign-in
  isn't supported (OPDS-3).
- Found on the way: a 401 from any desktop API route signs the web app out
  (`web/src/api.ts`), so catalogs report a refused sign-in as 403.

**SA-2 — Series as a first-class thing (P1, M)**
- [ ] A series page lists its books or issues in order, with read and unread counts and Continue
  series. Series come from metadata, local edits (LIB-3) and comic names (PAR-1).
- [ ] At the end of a book, the reader offers the next one in the series, or the next comic by
  date when it was opened from a decade (as C3.4 does on the server).

**SA-3 — Reading stats and goals (P2, M)**
- [ ] Time read per day, books finished per year, pages per session and streaks, kept only on
  this computer (as F6.3 plans for the server), with an optional yearly goal.
- [ ] Stats export as CSV, and they're included in the library backup (BKP-1).

**SA-4 — All notes across books (P2, S)**
- [ ] One page lists quotes, notes and bookmarks from every book, with search, filters by book
  and colour, and Markdown export (F6.4). It builds on the Quotes sidebar
  ([desktop/QUOTES.md](../../desktop/QUOTES.md)).

**SA-5 — Sync without a Monterrey server (P2, M)**
- [ ] KOReader sync (the kosync protocol): progress syncs with KOReader devices through a
  kosync server the reader chooses (F5.2).
- [ ] Import highlights from Kindle's `My Clippings.txt` and from KOReader's `.sdr` folders into
  Quotes and Notes, matched by title and text, with a preview before saving.

**SA-6 — Manga and webtoon reading (P1, M)**
- [ ] A comic whose ComicInfo says `YesAndRightToLeft`, or that comes from a manga source
  (MNG), opens right to left with the cover alone and pages paired after it.
- [ ] Long-strip comics (pages more than 3 times taller than wide) open in vertical scrolling
  with no gaps between pages, and remember it per book.
- [ ] Optional auto-crop of white or black page borders, per book, without changing the file.
- [ ] Checked with the RTL and long-strip fixtures in the desktop test path.

---

## Epic MNG — Free manga, like the Gutenberg gallery

**What a reader sees.** A **Manga** page in the Go menu, beside Project Gutenberg. It has
shelves of manga that can be read free and legally right now. Each shelf says where its books
come from. Some can be read in Monterrey, and some open on the publisher's own site.

**What's known (December 2026).**
- **VIZ Shonen Jump:** the latest three chapters of current series are free, with older ones for
  members ($3.99 a month). Free reading is in 10 countries only. There's no public API, and
  VIZ no longer sells memberships on the web. →
  [ANN](https://animenewsnetwork.com/news/2018-12-17/viz-new-shonen-jump-service-launches-with-70-catalog-manga/.140948),
  [App Store](https://apps.apple.com/us/app/594237344)
- **MANGA Plus (Shueisha):** free simultaneous chapters worldwide, mostly the first and latest
  few. The terms neither allow nor forbid other apps using its API, which is undocumented and
  used only by unofficial downloaders. →
  [Terms](https://mangaplus.shueisha.co.jp/terms/eng/)
- **MangaDex:** a documented public API, for non-profit use, that asks clients to report image
  loads to MangaDex@Home. Most of its chapters are fan translations. Official chapters there are
  only links out to services such as MANGA Plus. →
  [API limitations](https://api.mangadex.org/docs/2-limitations),
  [chapter images](https://api.mangadex.org/docs/04-chapter/retrieving-chapter)
- **Public domain:** Digital Comic Museum and Comic Book Plus offer Golden and Silver Age comics
  as CBR or CBZ, after a free registration. These are mostly Western comics, not manga. The
  Internet Archive has documented search and download APIs and public-domain comic
  collections. →
  [Comic Book Plus](https://www.openculture.com/2014/03/download-over-22000-golden-silver-age-comic-books-from-the-comic-book-plus-archive.html),
  [Digital Comic Museum](https://openculture.com/2018/11/free-download-15000-free-golden-age-comics-digital-comic-museum.html)
- **Manga Library Z** (licensed, free out-of-print manga) closed in November 2024. A 2025
  crowdfunding revival hasn't been confirmed. →
  [Nippon.com](https://www.nippon.com/en/japan-topics/g00710/manga-library-z-fighting-piracy-in-the-digital-age.html),
  [Archive Team](https://wiki.archiveteam.org/index.php/%E3%83%9E%E3%83%B3%E3%82%AC%E5%9B%B3%E6%9B%B8%E9%A4%A8Z)

**So the major publishers can be linked to, not read inside Monterrey,** unless one agrees
otherwise. Gutenberg works because its books are public domain and its catalog is published for
reuse. Current manga is neither.

**MNG-1 — Sources and their terms (P0, S)**
- [x] For each candidate, record:
  - its terms for other apps;
  - whether it has a documented API;
  - its regions, whether its pages are protected, and whether it's official.

  Candidates: VIZ, MANGA Plus, K MANGA (Kodansha), Comikey, Webtoon, MangaDex, the Internet
  Archive, Digital Comic Museum, Comic Book Plus, and any revived Manga Library Z.
- [x] Each source gets one of three modes:
  - **Read here**: public domain or openly licensed, with an API that allows it.
  - **Open on the publisher's site**: a link, opened in the browser.
  - **Not offered.**

  The table goes in `desktop/README.md`, with the date it was checked.

  Done 7 December 2026 (desktop/README.md, **Manga**). Comikey wasn't checked. VIZ's regions
  come from secondary sources.
- [ ] Ask VIZ and Shueisha whether a free reader may list their free chapters or link into them.
  Without a written yes, they stay links to their own series pages.
- [x] Never scrape a publisher's site, decode protected pages, or use an undocumented API, as the
  Gutenberg gallery never crawls catalog pages.

**MNG-2 — The Manga page (P0, M · after MNG-1)**
- [x] A Manga page, from the Go menu and the library, laid out like the Gutenberg gallery.
- [x] **From the publishers:** a shelf for each official service, with a curated list of its
  series that has free chapters.
  - The list ships with the app and can be refreshed from `design/manga-free.json` in this
    repository, never from the publisher's pages.
  - Each card has the title, the publisher, and Read free on [service], which opens the series
    in the browser.
  - Covers come from AniList's public API (free for non-commercial use, about 90 requests a
    minute). Each series' AniList id and cover URL are filled into `design/manga-free.json`
    when the list is curated. The app fetches a cover once, as a card comes into view, and keeps it
    in the image cache, as the Gutenberg gallery does. No covers are shipped in the repository or
    the installer. A missing or failed cover falls back to a title placeholder.
  - Nothing is scraped from publisher sites for covers either.

  Done 7 December 2026: `desktop/core/src/manga.rs` and `web/src/pages/MangaPage.tsx`. The list
  is built into the app, so changes to it reach readers with the next release. Until a series
  has its own `url`, Read free opens the service's search for the title (VIZ, WEBTOON, Tapas) or
  its front page (MANGA Plus, K MANGA). The webview never passes an address: the shell looks it
  up from the series and service. The country is picked on the Manga page, not in Settings.
- [ ] **Free to keep:** shelves from the Read-here sources (MNG-3). Read downloads into the
  library and opens the reader, like Gutenberg's Read.
- [x] The reader picks their country (never looked up from their address), so
  shelves show only services available there. VIZ's free chapters, for example, are in 10
  countries.
- [x] Offline, the page shows the saved list and the comics already downloaded.

**MNG-3 — Public-domain and openly licensed comics (P1, M · after MNG-1)**
- [ ] Comics from the Internet Archive come only from collections checked by hand (MNG-1),
  never from open search. Its rights metadata is written by whoever uploaded the item, and
  popular manga there are uploads without the publisher's permission. The checked collections
  are listed in a file in this repository, with their licence shown on each card.
- [ ] Other Read-here sources from MNG-1 are added the same way, with their attribution shown
  in the book's details and kept in its metadata.
- [ ] Downloads open as comics with SA-6's manga defaults when the source says they're manga.

**MNG-4 — Keeping up with a series (P2, M · after MNG-2)**
- [ ] A reader can follow a series on the Manga page. For Read-here sources, new issues show
  as New. For publisher links, following just pins the series to the top, since nothing can be
  checked without scraping.

  Publisher links done 7 December 2026: Follow adds a Following shelf at the top, kept with the
  reader's other choices on this device. New issues wait for the Read-here sources (MNG-3).
- [x] Nothing is checked in the background unless the reader turns it on, as with updates
  (UPD-1).

**MNG-5 — The same page on the web and the app (P2, M)**
- [ ] Once proven on the desktop, the Manga page's curated list is served by the server, so the
  web and the app can show it. Read-here downloads go into the server's Uploads library
  (admins), reusing V1.5's resumable uploads.

---

## Suggested order

1. **PAR-7, then PAR-1.** Done, apart from PAR-1's check on the home server's Marvel set. PAR-7 repeats
   before each release.
2. **MNG-1, then MNG-2.** Done, apart from asking VIZ and Shueisha, and the Free to keep shelves
   that wait on MNG-3.
3. **SA-1 and SA-6.** Catalogs and manga reading make the standalone reader feel complete.
   SA-1 is done, apart from page streaming ([backlog-kavita](backlog-kavita.md) OPDS-6).
4. **PAR-2 to PAR-4, SA-2.** Account, downloads, bookmarks and series, with the app's own
   stories. PAR-2 and PAR-3 are done on the desktop, apart from what waits on the server, and
   PAR-3 is done in the app too (A1.3 and A1.6).
5. **The rest** as P2: PAR-5, PAR-6, SA-3 to SA-5, MNG-3 to MNG-5.

## Open questions

- Should MangaDex be offered at all? Its API allows non-profit clients, but most of its chapters
  are fan translations of licensed manga. The draft leaves it Not offered, apart from links to
  its official chapters.
- Is a curated list of publisher links worth maintaining by hand? It goes stale as series end
  and free chapters change. The alternative is one card per service with no series list.
- Should the Manga page include Western public-domain comics (Golden Age), or stay manga only?
  The legally free comics with APIs are mostly Western.
- Should PAR-1's local splitting of multi-issue archives be on by default for local folders?
  A reader who opens one file might expect one book. For now it is, as on the server.
