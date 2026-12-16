# Server backlog: a self-hosted web reader to choose over Kavita

> **Archived 15 December 2026.** Kept for its history and evidence. Open work moved to the
> single [backlog.md](../../backlog.md), which cites these story ids. Links were updated for the move; the
> text is otherwise unchanged.

The goal is for **Cafe** (code name Monterrey) to be the server people pick when they want to
host their own books, comics and manga and read them in a browser. Today, for most of them,
that is [Kavita](https://www.kavitareader.com). This backlog covers what it takes to be a
serious alternative:

1. **The server:** easy to install, run and update on a NAS, a Pi or a VPS.
2. **The library:** series, metadata, filters and reading lists, where Kavita is strongest.
3. **The web reader:** better than Kavita's for books, and as good for comics and manga.
4. **Switching:** a way to move from Kavita without losing anything.

It sits beside the other backlogs and doesn't repeat them:
- [backlogv2.md](backlogv2.md) already has most of the library and account stories (F2, F3, F4,
  F7, F8). Here they're made concrete for the comparison with Kavita, and linked by number.
- [backlog-kavita.md](backlog-kavita.md) is about running Kavita **beside** Cafe and reading its
  OPDS catalog. This one is about not needing to.
- [backlog.md](backlog.md) has the reading experience (R1 to R9). The web reader stories here
  link to it.

- **Priority:** P0 means needed before recommending Cafe over Kavita, P1 means needed to
  compete well, and P2 is nice to have.
- **Size:** S is under a day, M is a few days, and L is a week or more.
- **"Today"** describes the code on 9 December 2026, and Kavita as of v0.9.1 (August 2026).

## Where things stand

**Where Cafe is already ahead**
- **Native apps:** apps for iPad, iPhone and Android, with offline downloads and a sync outbox.
  Kavita relies on its web reader and on third-party apps through OPDS.
- **Sync:** reading place, highlights, notes, bookmarks, collections and reading settings
  follow you between the web, the apps and the desktop, with "jump there or stay".
- **Search:** full-text search across every EPUB and PDF in the library, with the matching
  passages shown.
- **Reading EPUBs:** typography chosen with care (fonts, a measure that stays readable, warmth,
  two-page spreads), built on Readium.
- **A light server:** one Go binary with SQLite.

**Where Kavita is ahead**

| Area | Cafe today | Kavita | Story |
|---|---|---|---|
| Installing | Build the image from source with `make up` | A published multi-arch image, NAS templates | **SRV-1**, **SRV-4** |
| Libraries | Set by an environment variable; one kind | Added in the web, typed: Book, Comic, Manga, Light Novel, Image | **SRV-2**, **SRV-8** |
| Series | A name and a number on each book; a filter on the desktop | Series, volumes and chapters, with series pages | **SRV-7** (F2.1) |
| Metadata | Read from EPUB, PDF and ComicInfo; not editable | Editable in the web, with locked fields and cover choice | **SRV-9** (F2.2) |
| Browsing | Shelves, collections, search, decades | People, genres, tags, publishers; filters you can save and pin (smart filters) | **SRV-10** (F2.4) |
| Reading lists | None | Ordered lists across series, CBL import, shared by admins | **SRV-11** (F2.5) |
| Home page | Continue reading and shelves | Streams you can reorder: On Deck, Recently Added, Recently Updated | **SRV-12** (F3.2) |
| Highlights on the web | EPUB highlights and notes per book | Highlights with rich-text notes, an All Annotations page with export (v0.8.8) | **SRV-17** |
| Statistics | Reading speed only (`/api/me/reading-speed`) | Statistics pages for each reader and the server (v0.8.9) | **SRV-26** (F6.3) |
| Accounts | Admin-created accounts, library access | Roles, age ratings, invites by email, OIDC | **SRV-24**, **SRV-25** |
| Other devices | OPDS feed | OPDS, send to Kindle by email, Kobo sync (from v0.9.2) | **SRV-27** |
| Running it | Backups, disk check, rescan | Task scheduler, logs to download, server statistics | **SRV-6** |
| Languages | English only | Many, translated on Weblate | **SRV-23** (F8.5) |
| Web app | No install, no offline | Installable (PWA) | **SRV-20** (F8.1) |

**The web reader, compared with the app**
- **The web has:** EPUB, PDF (pdf.js, with a text layer), CBZ and CBR, spreads, webtoon
  scrolling, bookmarks, notes, search in the book, and look up.
- **The web doesn't have** what the app gained this month:
  - footnotes in a popup (PR-7);
  - the Back pill (PR-6);
  - printed page numbers (PR-5);
  - search in PDFs (PR-4);
  - full-screen images (PR-10);
  - the notes page across every book (PR-12).
- **The library grid** loads small covers lazily, but draws every book it has loaded, with no
  virtual scrolling. Nobody has tried it with a 20,000-book library.

---

## Epic SRV-A — Install, run and update

**SRV-1 — A published image (P0, M)**
Today the Compose file uses `monterrey:latest`, built on the machine from source.
- [x] CI publishes `ghcr.io/s4njee/cafe` for linux/amd64 and linux/arm64 on every release tag,
  with `:1.2.3`, `:1.2` and `:latest` tags, and an SBOM.
  *(`.github/workflows/server-image.yml`, with provenance. Go cross-compiles, so nothing runs
  under emulation. Pull requests build it without publishing. Still to do: push the first
  `v*` tag, then make the package public on GitHub.)*
- [x] **The README's quick start** is one `compose.yaml` to copy, with no clone and no build.
  It runs as a non-root user, has a health check, and keeps all state in `/data`.
  *(The user is Compose's `user:`, not `PUID` and `PGID`: the image is distroless, with no
  shell to change users at start.)*
- [x] **Book folders are mounted read-only.** Uploads go to their own folder.

**SRV-2 — Set up libraries in the browser (P0, M · F7.2)**
- [x] **First run:** the admin creates an account, then adds libraries by picking folders under
  the mounted root, choosing a kind (SRV-8) and a name. No environment variables are needed.
  *(The root is `MONTERREY_LIBRARY_ROOT`, `/books` by default. Folders are checked after
  following links, and can't overlap another library, the data folder or uploads. An empty
  library page sends admins to Admin.)*
- [x] **Libraries can be added, renamed, rescanned and removed** in Admin. Removing one asks
  first, and keeps reading history in case the folder comes back.
  *(A removed library's books are hidden and marked missing, never purged. Adding the same
  folder again revives the library with its id, books and reading state. New libraries are
  watched for changes straight away.)*
- [x] **`MONTERREY_LIBRARIES` keeps working.** Libraries it names show as set by the
  environment and can't be edited in the web.
  *(Their kind can change. A library dropped from the setting becomes one managed in Admin
  instead of being deleted; older servers' default `Library=/books` stays this way.)*

**SRV-3 — Safe updates (P1, S)**
- [ ] **Before a migration**, the server takes a backup (V1.1) and logs where it is. A failed
  migration leaves the database as it was and says how to go back to the previous image.
- [ ] Admin shows the running version. It shows a new release (from GitHub releases, checked
  once a day, can be turned off) with a link to its notes.
- [ ] Release notes list breaking changes and API version changes first.

**SRV-4 — Small machines and NAS boxes (P1, M)**
- [ ] **Measured on a Raspberry Pi 4 (2 GB) and a Synology-class NAS** with the reference
  library (R9.1) plus 10,000 comics:
  - memory while scanning and while idle;
  - time to the first page.

  Write down a budget, and say in the README what's needed to run it.
- [ ] Templates for Unraid Community Apps, TrueNAS apps and the Synology Container Manager,
  checked by installing each one once.

**SRV-5 — Big libraries (P0, M · C1.6)**
- [ ] **50,000 files:**
  - the first scan finishes in under 30 minutes on a Pi 4;
  - a rescan with no changes takes under a minute;
  - covers and the search index build in the background, and the library is usable as soon as
    the files are listed.
- [ ] **20,000 books in the library:** the page shows in under 1 second and scrolls smoothly,
  on the web (SRV-22) and in the app. The API pages every list.

**SRV-6 — Run it without a terminal (P1, M · V1.9, F7.3)**
- [ ] **A Tasks page in Admin:** scan, backup, cover rebuild, search index rebuild and cache
  prune. Each shows when it last ran, how long it took and when it runs next. Admins can start
  a task and change its schedule.
- [ ] **Logs:** the last 1,000 lines, and a zip of them to download for a bug report, with
  tokens and passwords removed.
- [ ] **Server statistics:** books, series, pages, disk use (books, covers, cache, backups),
  readers and devices.
- [ ] **Unreadable files:** listed with the reason and a button to try again.

## Epic SRV-B — The library

**SRV-7 — Series, volumes and issues (P0, L · F2.1)**
Kavita's library is built around series. Here a series is a name on each book.
- [ ] **A series as a record:** the books, a cover, a description, a reading direction, and
  the reader's progress across all of them.
- [ ] **Grouping rules, each with tests:**
  - EPUB: `belongs-to-collection` and `calibre:series`;
  - comics: ComicInfo `Series`, `Volume` and `Number`, then the file name (C2.1's rules);
  - manga: volume and chapter from the file name (`v01`, `c012`, `Vol. 3 Ch. 14.5`).
- [ ] **A series page on the web:**
  - the next book to read and how much is left;
  - volumes and issues in order, with specials apart;
  - "Mark all as read";
  - download the series.
- [ ] **Finishing one book** offers the next one in the series (PR-19).
- [ ] The library grid can show series instead of books, as a choice per library.
- [ ] **The same in the app, OPDS and the desktop,** through one API (`/api/series`).

**SRV-8 — Kinds of library (P0, S)**
- [ ] **Books, Comics and Manga.** The kind sets the defaults:
  - [x] reading direction *(a comic in a Manga library reads right to left unless its file
    says otherwise; the server sends it, so the web and the app follow)*;
  - [ ] whether the series grid is on *(waits for the series grid, SRV-7)*;
  - [x] fit and spreads in the comic reader *(the readers' defaults, fit page and automatic
    spreads, suit all three kinds; spreads follow the reading direction)*;
  - [ ] how files are grouped into series (SRV-7).

  A book or series can override any of them. *(A book's own reader settings override the
  direction today; series overrides wait for SRV-7.)*

**SRV-9 — Edit metadata in the web (P1, M · F2.2)**
- [ ] **Edit** title, series and number, authors and other people, description, genres, tags,
  publisher, date, language and age rating, for a book or a whole series. Admins only, or a
  role that allows it (SRV-24).
- [ ] **Locked fields:** an edited field is locked, so a rescan doesn't overwrite it. A lock
  icon unlocks it.
- [ ] **Covers:** upload one, pick a page of a comic, or go back to the file's own.
- [ ] **Bulk edit:** select books in the grid and set the series, a tag or the age rating.
- [ ] Changes reach the apps through sync. The files are never written to.

**SRV-10 — Browse and filter (P1, M · F2.4)**
- [ ] **Pages for each person, genre, tag and publisher,** with their books and series. Every
  name on a book page links to them.
- [ ] **A filter bar** for the library: kind, library, format, read status, people, genre, tag,
  publisher, year, language, age rating and length. Sort by title, author, date added, date
  read, release date or length.
- [ ] **Saved filters**, which can be pinned to the home page or the sidebar, like Kavita's
  smart filters. They sync to the app.

**SRV-11 — Reading lists (P1, M · F2.5)**
- [ ] **An ordered list** of books and issues from any series, such as a crossover event or a
  course's reading order. Each reader can make their own. Admins can share one with everyone.
- [ ] **Import CBL files** (v1 XML and v2 JSON), matching issues by series, number and year.
  Unmatched entries are listed so they can be fixed by hand.
- [ ] **Reading through the list:** "Continue" opens the next unread entry.
- [ ] **Download the list** in the app.

**SRV-12 — A home page that shows what's next (P1, S · F3.2)**
- [ ] **Shelves:**
  - Continue reading;
  - On deck (the next issue of a series you're reading);
  - Recently added;
  - Recently updated series;
  - Want to read;
  - pinned saved filters.
- [ ] Each reader can reorder and hide shelves. The order syncs.

**SRV-13 — Metadata from online sources, without a subscription (P2, L · F2.3)**
Kavita's online metadata is part of the paid Kavita+.
- [ ] **Opt-in providers that need no account:** Open Library for books, AniList for manga.
  ComicVine only when the admin adds their own API key.
- [ ] **Matching:** the admin reviews each match before it's applied, and fields they've
  locked (SRV-9) are never overwritten.
- [ ] **Nothing is sent** until a provider is turned on: no titles, no file names. The
  settings page says what each provider receives.

## Epic SRV-C — The web reader

**SRV-14 — The app's reading tools on the web (P0, M)**
- [ ] Bring the app's textbook work from this month to the web reader, with the same rules and
  shared test fixtures:
  - footnotes in a popup with "Go to note" (PR-7);
  - the Back pill after a jump (PR-6);
  - printed page numbers and Go to page from them (PR-5);
  - search in PDFs from the server's index (PR-4);
  - a full-screen image viewer with zoom (PR-10).
- [ ] **Wide tables and long code lines** scroll sideways instead of breaking up (PR-10's CSS,
  shared with the app).

**SRV-15 — Highlights in PDFs on the web (P1, M · PR-14)**
The app can't select text in PDFs (PR-14), but the web reader already draws pdf.js's text
layer.
- [ ] Select text in a PDF to highlight it or add a note. It's stored with the page and the
  text's position, and syncs like EPUB highlights.
- [ ] The app shows PDF highlights in its notes lists and the Notes page even before it can
  draw them on the page.

**SRV-16 — Comics and manga as good as Kavita's reader (P0, M · R5)**
- [ ] **Fit choices,** remembered per series:
  - width;
  - height;
  - original size;
  - fit the screen.
- [ ] **Layouts:** single pages, two pages with smart spreads (R5.2), and webtoon scrolling.
  Manga reads right to left.
- [ ] **No waiting on a turn:** the next 3 pages are fetched ahead at the screen's width (AVIF
  where the browser decodes it). Paging through 300 pages keeps memory flat in the browser.
- [ ] **A page strip** to jump through the issue, and keys for every action. Swipes and pinch
  zoom work in phone and tablet browsers.
- [ ] **Bookmark a page** with a thumbnail of it, which Kavita calls image bookmarks.
  Bookmarks for the issue and for all issues are listed.
- [ ] **At the end of an issue,** the next one opens without going back to the library (SRV-7).

**SRV-17 — Notes across every book on the web (P1, S · F6.4, PR-12)**
- [ ] The app's Notes page on the web: highlights and notes from every book, with search, a
  filter by book and colour, and **Export all** as a zip of Markdown, one file per book.
- [ ] **Longer notes:** notes keep line breaks and basic Markdown (bold, italics, lists,
  links), shown formatted on every client.

**SRV-18 — Fonts and themes of your own (P2, M · R2.2)**
- [ ] **Upload a font** (TTF, OTF, WOFF2, including variable fonts) for everyone on the server.
  It shows in the font list on the web and in the app, which downloads it.
- [ ] **Page themes:** a reader can make their own page and text colours. They sync like
  reading settings.

**SRV-19 — Accessibility on the web (P1, M · R7)**
- [ ] **Everything works by keyboard,** with visible focus. The library, the reader and the
  sheets pass WCAG 2.2 AA in an axe check run in CI.
- [ ] **Screen readers:** VoiceOver on iPad Safari and NVDA on Firefox can read a book page by
  page, and announce the page turns.

## Epic SRV-D — The web app everywhere

**SRV-20 — Install it and read offline (P1, L · F8.1)**
- [ ] A web app manifest and a service worker, so Cafe installs from Chrome, Edge, Safari on
  iPad and Android browsers, with its own icon.
- [ ] **Keep for offline** on a book downloads it into browser storage. Positions, highlights
  and notes made offline are sent when back online, with the app's sync rules.
- [ ] **Storage:** a list of offline books with their sizes, and a button to remove them.

**SRV-21 — Phone and tablet browsers (P1, M)**
- [ ] **The library and the readers on an iPhone and an iPad in Safari, and an Android phone
  in Chrome:**
  - safe areas;
  - toolbars that hide while reading;
  - the same tap zones as the app;
  - no accidental zoom or text selection while turning pages.
- [ ] Added to the e2e tests with Playwright's iPhone and iPad device profiles.

**SRV-22 — A fast web app (P1, M)**
- [ ] **A budget, checked in CI:** the library route's JavaScript is under 250 KB gzipped.
  pdf.js, the AVIF decoder and the readers load only when a book opens.
- [ ] **The library grid** draws only the rows on screen. Covers already load lazily at a
  small size. 20,000 books scroll smoothly.
- [ ] **On a Pi 4 server, over Wi-Fi:**
  - the first page shows in under 2 seconds on a cold load;
  - a book opens in under 1 second.

**SRV-23 — Translations (P2, M · F8.5)**
- [ ] Strings move into message files, with plurals and dates formatted for the language.
  Start with the languages of the first users who ask.
- [ ] Contributions come through Weblate or plain pull requests on the files.

## Epic SRV-E — Readers and accounts

**SRV-24 — Invites and roles (P1, M · V1.8, F4.3)**
- [ ] **Invite links** that expire, made by an admin, for one person and a set of libraries.
- [ ] **Roles:** Admin, and permissions to download, upload, edit metadata, or only read.
- [ ] **Age ratings:** a reader can be limited to an age rating. Books without one are hidden
  or shown, as the admin chooses.

**SRV-25 — Sign in with your own provider (P1, M · F4.1, F4.2)**
- [ ] **OpenID Connect**, checked with Authentik, Authelia, Keycloak and Pocket ID. New users
  can be created on first sign-in, or only linked to existing ones.
- [ ] **Two-factor sign-in (TOTP)** for password accounts.
- [ ] **The apps sign in through the provider too:** the system browser, then back to the app.

**SRV-26 — Reading statistics (P2, M · F6.3)**
- [ ] **For each reader:**
  - time read and pages read per day, week and year;
  - books finished;
  - the longest streak;
  - favourite authors and genres.
- [ ] **Goals:** a yearly goal is optional, and progress is shown without nagging.
- [ ] **For the admin:** totals for the server, without one reader's history being visible to
  others.

**SRV-27 — E-readers (P2, M · F5.2, F5.3)**
- [ ] **Send to Kindle:** by email, through SMTP that the admin sets up.
- [ ] **KOReader sync:** F5.2, with backlog-kavita.md's lessons.
- [ ] **Kobo:** decide after seeing how Kavita's Kobo sync (v0.9.2) works in practice.

## Epic SRV-F — Switching from Kavita

**SRV-28 — Import from Kavita (P1, L)**
The best reason to try Cafe is losing nothing by switching.
- [ ] **Read a Kavita server** through its API (an admin's key) or a copy of its `kavita.db`.
  Import, matched to Cafe's books by file path:
  - users;
  - reading progress;
  - Want to Read;
  - collections;
  - reading lists;
  - ratings;
  - annotations;
  - locked metadata.
- [ ] **Try it first:** a dry run shows what will be imported and what can't be matched, before
  anything is written. Running it again doesn't make duplicates.
- [ ] Kavita's passwords can't be moved: users get invite links (SRV-24) or sign in with OIDC.

**SRV-29 — Measured beside Kavita (P1, S · KAV-1)**
- [ ] With Kavita running on the same folders (KAV-1), compare:
  - first scan and rescan times;
  - memory when idle and when scanning;
  - the library's load time;
  - time to open a book;
  - page turns in the comic reader.

  Record the numbers in `docs/kavita-comparison.md`, and redo them each release until Cafe
  is ahead or level.

**SRV-30 — An honest comparison page (P2, S)**
- [ ] A section in the README, from SRV-29's numbers and the table above: what Cafe does
  better, what Kavita does better, and who should pick which. It's updated when either one
  changes.

---

## Suggested order

1. **SRV-1, SRV-2, SRV-8.** Without a published image and libraries set up in the browser,
   nobody tries Cafe.
2. **SRV-7, SRV-16, SRV-14.** Series and the comic reader are why people use Kavita. The
   textbook tools are why they'd stay.
3. **SRV-5, SRV-22, SRV-29.** Big libraries, a fast web app, and the numbers to show it.
4. **SRV-9, SRV-10, SRV-12, SRV-11, SRV-28.** Metadata, browsing and switching.
5. **SRV-24, SRV-25, SRV-20, SRV-21, SRV-17, SRV-15, SRV-6, SRV-3, SRV-4, SRV-19.**
6. **The P2s:** SRV-13, SRV-18, SRV-23, SRV-26, SRV-27, SRV-30.

## Open questions

- **Which readers come first: comic and manga readers, or ebook readers?** Kavita started with
  manga. Cafe started with books. If manga readers matter most, SRV-16 moves above SRV-14.
- **What's the image called?** `ghcr.io/s4njee/cafe` matches the public repo. The code, the
  environment variables (`MONTERREY_*`) and the API stay under the code name, so nothing
  breaks for existing servers. Should the variables also accept `CAFE_*`?
- **How big is the biggest library to support?** 50,000 files (SRV-5) is a guess.
- **Should series replace books** as the main view in comic and manga libraries by default, as
  in Kavita, or stay a choice?
- **Would Cafe ever offer paid extras like Kavita+?** This backlog assumes not. Online metadata
  (SRV-13) uses free providers or the admin's own keys.

Sources for Kavita's features: its [releases](https://github.com/Kareadita/Kavita/releases), the
[v0.9.0 notes](https://github.com/Kareadita/Kavita/discussions/4659), the
[EPUB reader guide](https://wiki.kavitareader.com/guides/readers/epub/), the
[filtering guide](https://wiki.kavitareader.com/guides/features/filtering/) and the
[reading lists guide](https://wiki.kavitareader.com/guides/features/readinglists/).
