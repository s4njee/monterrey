# Monterrey backlog v2: server and app priorities, then a full-featured book server

> **Archived 15 December 2026.** Kept for its history and evidence. Open work moved to the
> single [backlog.md](../../backlog.md), which cites these story ids. Links were updated for the move; the
> text is otherwise unchanged.

M0–M5 of [plan.md](../../plan.md) are built, and so is group 1 of the reader-quality
[backlog.md](backlog.md). Monterrey now runs on a VPS and on a Raspberry Pi. This backlog
covers what comes next for the **server** (Go, plus the web app it serves) and the **Flutter
app**:

- **Part 1:** the highest-priority items, from what's known to be missing or fragile today.
- **Part 2:** what it takes to become a full-featured book server and client, on a par with
  Kavita, Komga, Calibre-Web and BookLore.

Reader-quality stories (typography, footnotes, comics fit and zoom) stay in
[backlog.md](backlog.md), and the desktop app in [desktop/plan.md](../../desktop/plan.md). This file
only points to them where they rank among the top priorities.

- **Priority:** P0 is next, P1 should follow soon after, and P2 is nice to have.
- **Size:** S is under a day, M is a few days, and L is a week or more.
- **IDs:** `V` is server, `A` is app, `F` is full-featured.
- **Desktop:** each open story that readers see in a client ends with a *Desktop:* line. It says
  whether Monterrey Desktop gets it through the shared web pages and reader, needs its own work (a
  story in [backlog-desktop.md](backlog-desktop.md)), or doesn't apply. Server-only stories
  have none.
- **"Today"** notes describe the code as of 2026-12-04.

---

## Where things stand

- **Server:**
  - Scans folders of EPUB, CBZ, CBR and PDF (CB7 isn't indexed).
  - Accounts, device tokens, sign-in limits that work behind a proxy.
  - Sync of progress, status, highlights, notes, collections and settings.
  - In-book search, admin uploads (up to 512 MiB), per-user library access (API only).
  - OpenAPI spec checked against the routes.
  - No backups, no OPDS, no bookmarks.
- **Deployments:**
  - VPS (25 GB disk, 89% full after a cache prune).
  - Raspberry Pi `orion` (Cloudflare Tunnel set up, waiting on a domain).
- **Web:** library, detail, EPUB and comic readers, two-page spreads (Auto), notes, admin.
- **App:**
  - Android verified on the emulator, iPad verified from screenshots.
  - Offline downloads, sync outbox, settings sidebar.
  - No two-page spreads yet.
  - No real Android phone or iPhone tested.
  - No release builds.

---

## Part 1 — Highest priority

### Server

**V1.1 — Back up the database (P0, S)**
As the admin, I want reading progress and highlights to survive a dead disk or a bad upgrade.
Today `monterrey.db` exists only on the VPS's and the Pi's disks, with no copies.
- [x] A nightly `VACUUM INTO` writes to `DATA_DIR/backups` and keeps the last 14 copies. A
  `monterrey backup` and `monterrey restore <file>` CLI exists.
- [x] Restore is tested in CI against a fixture database, and documented in `deploy.md`.
- [ ] Optional: a copy off the machine (`MONTERREY_BACKUP_COMMAND`, for example an `rclone copy`
  to a bucket). This is the first half of ADR 0006's "Later".
- [x] The admin page shows the last backup's time and size, and a warning if it is over two
  days old.

*Status:* done except the off-machine copy. `MONTERREY_BACKUP_INTERVAL` (24h) and
`MONTERREY_BACKUP_KEEP` (14) set the schedule; a lock file stops two servers on one data
folder, and stops a restore while the server runs. The restore test builds its database in
the test rather than using a checked-in fixture.

**V1.2 — Keep the disk from filling (P0, S)**
Today a full VPS disk stopped image builds, and a full disk would stop SQLite saving progress.
- [x] The resized comic page cache gets a cap, `MONTERREY_PAGE_CACHE`, default 2 GB. Over the
  cap, the least recently read books' folders are deleted (ADR 0006, step 3).
- [x] `tools/deploy-vps.sh` prunes Docker's build cache after each build, as `deploy-pi.sh`
  already does.
- [x] The admin page shows free space for the data folder. Below 1 GB it warns, and uploads are
  refused with a clear message.

*Status:* done. The threshold is `MONTERREY_MIN_FREE` (1 GB). Below it, uploads get `507`
and pages stop being cached. The uploads disk is shown too when it isn't the data disk.

**V1.3 — Fast comic pages from open archives (P0, S)**
Today every page request reopens the CBZ and reads its central directory again.
- [ ] A cache of open archives (8 entries, keyed by book id and fingerprint) serves pages.
  Measure a 500 MB CBZ's page times before and after (ADR 0006, step 3).

**V1.4 — CBR and CB7 on the server (P0, M)**
Today CBR files are invisible on the server and the web, though the desktop app reads them
(backlog R5.4).
- [x] Go's own reader: `nwaples/rardecode` (BSD, its own code rather than UnRAR's, so there's
  no UnRAR licence to ship). Pages are read from the archive on demand; a solid archive is
  read from its start up to the page, and resized pages are cached as for CBZ
  ([backlog-comics.md](backlog-comics.md) C1.4).
- [x] CBR is scanned, gets covers and metadata (including `ComicInfo.xml`), and streams
  pages like CBZ. An archive is ZIP or RAR by its contents, whatever its extension. The app
  downloads comics with `?as=cbz`, which repacks a CBR as a ZIP as it's sent.
- Not done: CB7.

**V1.5 — Large uploads that resume (P0, M)**
Today an upload is one request. Cloudflare's free plan stops requests at 100 MB, so a 500 MB
CBZ can't be uploaded through the Pi's tunnel, and a dropped connection starts it over.
- [ ] Uploads go in chunks (for example 50 MB) to a resumable upload endpoint. tus is the
  standard protocol; a small one of our own is also fine.
- [ ] The web upload shows overall progress and continues after a network drop or a page reload.
- [ ] A finished upload is checked and published exactly as now (hidden staging folder, then
  atomic link).

**V1.6 — Bookmarks (P0, S)**
Today there are none (backlog R4.5).
- [ ] A bookmark is a Locator with an optional label, synced like highlights (tombstones and
  last-write-wins).
- [ ] The web reader and the app have a bookmark button in the reader chrome, and a Bookmarks
  tab next to Contents and Notes.

*Desktop:* its own work, PAR-4. The desktop's local bookmarks (RDR-2) are sent on first sync.

**V1.7 — Library access in the admin page (P0, S)**
As the admin, I want to give a friend the manga library and nothing else. Today the API takes
`libraryIds` when creating or editing a user, but the admin page has no control for it.
- [x] The user form has a "Libraries" choice: all, or a list of checkboxes.
- [x] A test checks that a limited user can't open, search, download or see covers of books in
  other libraries.

*Status:* done. Readers have a "Can see" column with **Change**, and unknown library ids are
refused with `400`.

**V1.8 — Invite links (P1, S)**
As the admin, I want to send a friend a link instead of choosing their password for them.
- [ ] The admin page creates a one-time link that expires after 7 days. It's preset with the
  libraries the new user can see.
- [ ] Opening the link shows a sign-up form for a username and password. The app's connect
  screen accepts the link too.

*Desktop:* its own work: the Server page takes the link too (PAR-2).

**V1.9 — Health and status page (P1, S)**
- [ ] The admin page shows:
  - the version;
  - uptime;
  - book counts per library;
  - the last scan and its duration;
  - failed files (already shown);
  - disk use (V1.2);
  - the last backup (V1.1).
- [ ] `/readyz` fails while the database is unreachable or the disk is full, for Docker
  health checks and uptime monitors.

**V1.10 — Clients that are too old (P1, S)**
- [ ] Clients send their version. The server answers `426` with "Update Monterrey" when a
  client is older than the API it needs (plan.md S6.1.2). The app and web show the message
  instead of failing in odd ways.

*Desktop:* its own work: the desktop core sends its version and shows the message (PAR-2).

### Flutter app

**A1.1 — Test on real devices (P0, M)**
Today the app has been tested on the Android emulator and on one iPad (plan.md S2.0.1).
- [ ] An iPhone and a physical mid-range Android phone each run through:
  - sign-in;
  - downloading;
  - reading an EPUB and a comic offline;
  - sync both ways with the web.
- [ ] Release-build page turns on the Android phone: p95 frame time ≤ 16.7 ms.
- [ ] The five sample Locators restore on iOS within one position of Android and the web.
- [ ] What breaks becomes stories here.

*Desktop:* doesn't apply. The desktop's release checks are in
[desktop/README.md](../../desktop/README.md#checking-parity-with-the-app).

**A1.2 — Install builds without a cable (P0, M)**
Today the app is built from source onto each device. Builds signed with the free Apple team
expire after 7 days.
- [ ] Android: CI builds a signed release APK. Installing it on the friend's phone is
  documented.
- [ ] iOS: decide between a paid Apple Developer account (TestFlight, about $99 a year) and
  rebuilding every week. Write down the decision and the steps it needs.

*Desktop:* doesn't apply. Desktop installers are built by the Desktop release workflow.

**A1.3 — Home and away addresses (P0, S)**
Today the app stores one server URL, but the server is reached on the LAN at home and through
Tailscale or a tunnel away (plan.md S6.2.1).
- [x] The connect screen takes a home URL and an away URL. The app uses whichever answers
  `/healthz` first, and checks again when the network changes.
- [x] Settings shows which one is in use.

  Done 7 December 2026. Sign-in tries home, then away. After that both are asked for
  `/healthz` at once on start, every 5 minutes, after a network error (at most once every 15
  seconds), and when the device's network addresses change (checked every 30 seconds and on
  return to the app). The home address stays the account's key, so switching never signs out.
  Settings shows "· in use" beside the one in use, and the away address can be added, changed
  or cleared there. Checked on the Android tablet emulator with a dead home address.

*Desktop:* done (PAR-3): an away address on the Server page, probed with home.

**A1.4 — Two-page spreads in the app (P0, M)**
Today the web has Pages: Auto and comic pairs (backlog R3.1, R5.2), but the app forces one
column.
- [x] EPUB: Auto, One page and Two pages, with the web's rule (landscape and at least 900 points
  wide). As on the web, two columns fall back to one when a column would hold fewer than 40
  characters (with the settings sidebar open, say). `paper.css` lifts Readium CSS's own 60em
  limit on two columns, and the margins now allow for Readium's wider gutters on big pages.
- [x] Comics: the same pairing rules as the web, with the same tests: the cases live in
  `design/spreads.json` and run in both `spreads.test.ts` and `spreads_test.dart`. The cover
  alone, a double-page spread alone, right-to-left manga. Layouts are Auto, Single page, Two
  pages and Vertical scrolling; an old "Two pages in landscape" choice becomes Auto.
- [ ] Checked on the iPad held sideways. (Checked on the Android tablet emulator, both ways up.)

*Desktop:* through the shared reader (done).

**A1.5 — Bookmarks and footnotes (P0, M)**
- [ ] Bookmarks, with V1.6.
- [ ] Footnotes open in a popover over the page, on both the app and the web (backlog R4.4).

*Desktop:* bookmarks are its own work (PAR-4). Footnotes come through the shared reader.

**A1.6 — Download manager (P1, M)**
Today each book downloads on its own, and Settings lists them with the total storage used.
- [x] A queue with progress, pause and cancel, which carries on in the background (iOS
  background `URLSession`, Android WorkManager).
- [x] "Download next 3 in series" and "Remove finished books".
- [x] A storage limit, with the oldest finished books removed first.

  Done 7 December 2026, with `background_downloader`: its native queue (two at a time) runs on
  WorkManager and background `URLSession`, and survives the app being killed. Paused and
  failed books are kept across a restart, and Resume carries on with a `Range` request, using
  the address and token in use now. Settings lists the queue with Pause, Resume, Try again and
  Cancel, a storage limit (1 to 50 GB) and Remove finished books; the book page has the same
  controls and "Download next 3 in series". The limit only removes books marked finished,
  oldest finished first. Checked on the Android tablet emulator through a slow proxy (pause,
  kill the app, resume with `Range`); not yet checked on iOS.

*Desktop:* done (PAR-3): a queue that resumes after a restart, next 3 in series, Remove
finished books and a storage limit.

**A1.7 — Phones and accessibility (P1, M)**
Today phone layouts and screen readers are partly checked (plan.md S5.7.1, S5.7.2).
- [ ] Every screen works on an iPhone SE-size phone, and at 200% text.
- [ ] A TalkBack and a VoiceOver walk-through of library, detail and reader, with their fixes.

*Desktop:* screen readers are its own work (Orca checks in
[desktop/backlog-desktop.md](desktop/backlog-desktop.md)). Phone sizes don't apply.

---

## Part 2 — Toward a full-featured book server

### F1 Formats

**F1.1 — PDF (P1, M)**
- [x] PDFs are scanned for metadata, covers and page counts. PDFium runs as WebAssembly
  (go-pdfium on wazero), so the server stays CGO-free; the cover is page 1, drawn.
- [x] The app reads them with Readium's PDF navigators, and the web with pdf.js (lazy, with
  range requests, so a large PDF opens without downloading it whole).
- [x] Positions sync as page plus progression: href `publication.pdf`, `position` and
  `page=N`. The outline becomes Contents.
- Not done: text selection, highlights and search in PDFs, on both clients. On Android the
  page is always fitted to the width (Readium's Pdfium adapter has no fit-page setting);
  iOS fits the whole page. The desktop reads server PDFs too, a byte range at a time.

**F1.2 — Fixed-layout EPUB (P1, L)**
Picture books, cookbooks and some manga are fixed-layout EPUBs (backlog R3.5).
- [x] The server records an EPUB's layout (`layout: "fixed"` on the book) and counts pages
  left rather than minutes for it, as the clients do. Type settings are hidden for these books.
- [x] Spreads follow the Pages choice (Auto: two pages in landscape on wide screens), with the
  cover alone and right-to-left books paired right to left on the web.
- [x] The web fits the whole page or the page's width and zooms 100–400% from the settings,
  remembered per book; a page bigger than the reader scrolls. Pinching zooms on touch screens.
- [x] The app fits the whole page and zooms with a pinch or a double-tap. On Android the
  reader takes the pages' shape, since Readium there fits pages to their width and crops the
  rest, and the margins beside the pages turn them too.
- Not done: the app's zoom isn't remembered and it has no page-width fit (flutter_readium has
  no fit setting). Readium for Android pairs pages left to right whatever the book's
  direction, so right-to-left books show one page on Auto there. Checked on the web and an
  Android tablet; not on iOS or the desktop app.

**F1.3 — MOBI, AZW3 and FB2 by conversion (P2, M)**
- [ ] With Calibre's `ebook-convert` installed (an optional sidecar image), these are
  converted to EPUB on scan. The original is kept for download.

**F1.4 — Audiobooks (P2, L)**
- [ ] Out of scope unless asked for. Audiobookshelf already does this well. It would need its
  own player, its own sync and its own position model.

### F2 Metadata and organisation

**F2.1 — Series as a first-class thing (P0, M)**
Today series come from `ComicInfo.xml`, the EPUB's `belongs-to-collection`, and comic file
and folder names such as `197406 Amazing Spider-Man v1 133` (backlog-comics C2.2). There is no
series page.
- [ ] A Series page shows the volumes in order, read and unread counts, and a "Continue
  series" button.
- [ ] Finishing a volume offers the next one. In the app, it can download the next one
  automatically.
- [ ] The library can be browsed by series, with one cover per series.

*Desktop:* through the shared web pages. The local API needs the same series endpoints, for
local books.

**F2.2 — Edit metadata (P1, M)**
- [ ] The admin can edit title, authors, series and number, description, tags, language and the
  cover image.
- [ ] Edits are stored in the database as overrides, and never written into book files. A
  rescan keeps them.

*Desktop:* doesn't apply to server books (the admin edits them). Editing local books is in
[desktop/backlog-prod.md](desktop/backlog-prod.md).

**F2.3 — Metadata from online sources (P1, L)**
- [ ] Books are matched by ISBN, title or author: Open Library, then Google Books.
- [ ] Comics and manga: AniList or MangaUpdates for manga, ComicVine for Western comics (with an
  API key).
- [ ] Matches are proposed for review and never applied silently. They fill gaps; they don't
  replace what the file says unless the admin accepts.

**F2.4 — Tags, genres and filters (P1, M)**
- [ ] Tags and genres come from the files, from F2.2 and from F2.3.
- [ ] The library filters by tag, author, series, language, format, read status and year,
  combined.
- [ ] A filter can be saved as a smart shelf, synced like collections.

*Desktop:* local books already have catalog filters and saved searches. Server books follow
through the shared web page.

**F2.5 — Reading lists (P2, S)**
- [ ] Ordered lists that cross series (for example a crossover event's reading order), shared
  between users or kept private.

*Desktop:* through the shared web pages, once the local API serves the lists.

**F2.6 — Duplicates (P2, S)**
- [ ] The admin page lists likely duplicates: the same fingerprint in two places, or the same
  ISBN or series number. Users choose which copy to keep showing.

### F3 Discovery and search

**F3.1 — Search inside every book (P1, M)**
- [x] Text extracted at scan time feeds an SQLite FTS5 index. Searching the library also
  searches book text, with results grouped by book and a snippet that jumps to the place.

**Status report.** The server indexes readable EPUB text and PDF text layers, including for
existing books on their next scan. Web and mobile Library search group up to three matching
passages per book. Chromium verified a jump to visible EPUB text and to the correct PDF page.
Server tests cover reindexing, replacements, removals and library permissions. Image-only
comics and scans remain searchable by metadata without OCR. The offline desktop catalog uses
its existing local search. [Reader setup](../../README.md#search-inside-your-library)

**F3.2 — Recently added and "on deck" (P1, S)**
- [ ] The home page gets a "Recently added" row and an "On deck" row: the next unread volume
  of each series you're reading.

*Desktop:* through the shared web page. The local API needs the same rows for local books.

**F3.3 — New-book notifications (P2, S)**
- [ ] New volumes in a series you read show a badge in the app and web. Optional webhook or
  ntfy push for the admin.

*Desktop:* through the shared web pages.

### F4 Users and access

**F4.1 — Two-factor sign-in (P1, S)**
The VPS is on the open internet.
- [ ] TOTP as an optional second factor, with recovery codes. Device tokens, once issued, aren't
  asked again.

*Desktop:* its own work: the Server page's sign-in asks for the code (PAR-2).

**F4.2 — Single sign-on (P2, M)**
- [ ] OpenID Connect (Authentik, Authelia, Pocket ID, Google). Users are matched by email or
  created on first sign-in, with default libraries.

*Desktop:* its own work: sign-in through the system browser (PAR-2).

**F4.3 — Age ratings (P2, S)**
- [ ] A per-user maximum age rating, from `ComicInfo.xml` and F2.2, for a household with
  children.

**F4.4 — Personal API tokens (P2, S)**
- [ ] Users can create named tokens for scripts and integrations, with read-only or read-write
  scope.

### F5 Working with other apps and devices

**F5.1 — OPDS catalogs (P1, M)**
- [x] OPDS 1.2 and 2.0 at `/opds`: navigation by library, series and collections, plus
  recent, search and download links.
- [x] OPDS-PSE streams indexed CBZ and CBR pages as JPEG. Use the explicit Atom catalog for
  clients that only implement streaming on OPDS 1.2.
- [x] Sign in with Basic auth or a named, revocable catalog-only token. General read-only and
  read-write API tokens remain under F4.4.

**Status report.** Server integration tests cover both feed formats, pagination, search,
library and collection permissions, EPUB/PDF/comic downloads, and comic page streaming.
Chromium verified token creation and revocation through the account screen. Third-party
reader apps were not exercised on physical devices. [Reader setup](../../README.md#read-with-another-app-using-opds)

**F5.2 — KOReader sync (P1, S)**
- [ ] A kosync-compatible endpoint, so e-ink readers running KOReader keep a position. It
  converts to the nearest Locator where the book matches.

**F5.3 — Send to e-reader (P2, M)**
- [ ] "Send to Kindle or Kobo" by email: an SMTP setting and a per-user device address. The
  book is converted where needed (F1.3).

**F5.4 — Import from Calibre (P2, M)**
- [ ] Read a Calibre library's `metadata.db` to take over series, tags, ratings and custom
  covers on first scan.

**F5.5 — Export annotations (P2, S)**
Today each book's notes export to Markdown.
- [ ] Export all books at once, as Markdown in a zip or as a Readwise CSV. Optionally, sync to
  an Obsidian folder.

*Desktop:* each book's notes already export to Markdown (RDR-3). Exporting all books is its own
work.

### F6 Reading features

**F6.1 — Read aloud (P1, L)**
- [ ] Text-to-speech that highlights the sentence being read and turns pages: Readium TTS in
  the app, and the Web Speech API on the web.
- [ ] Speed and voice settings, a sleep timer, and lock-screen controls in the app.

*Desktop:* its own work, PAR-6.

**F6.2 — Look up words (P2, M)**
- [x] Select a word or a phrase of up to four words to look it up (backlog R4.7). iOS offers
  the system Look Up. Android has no system dictionary, so Look up offers the apps that take
  selected text (dictionaries, Translate) beside Wiktionary, or opens Wiktionary when there are
  none. The web opens Wiktionary in a new tab. Wiktionary is searched in the book's language.
  The rules and their cases are shared: `design/lookup.json`.
- [x] Search in book in the selection menu, on both clients, opens search with the selection.
- The desktop opens Wiktionary in the browser (RDR-3). Not done: on Android the selection stays
  marked over the search sheet (flutter_readium can't clear it), and newer choosers show
  Wiktionary as the browser's name. Checked on the web and an Android tablet; not on iOS.

**F6.3 — Reading stats and goals (P2, M)**
- [ ] Time read per day, books finished per year, pages per session, and streaks. An optional
  yearly goal (plan.md S5.4.2). Stats stay private to each user.

*Desktop:* through the shared web page. The local API needs the same stats for local books.

**F6.4 — All notes across books (P2, S)**
- [ ] One page listing highlights and notes from every book, with search and filters.

*Desktop:* through the shared web page, once the local API serves notes from every book.

### F7 Storage and operations

**F7.1 — Books in S3-compatible storage (P2, L)**
- [ ] [ADR 0006](../adr/0006-s3-storage.md) / backlog R10.1. Parked while the Pi holds the
  library. It becomes P1 if the VPS stays the main server.

**F7.2 — Manage libraries in the web (P1, M)**
Today libraries are set with `MONTERREY_LIBRARIES` and a restart.
- [ ] The admin can add, rename and remove libraries in the web, from folders the container can
  see.
- [ ] Each library has its own scan interval and a scan button that shows progress.

**F7.3 — Metrics and logs (P2, S)**
- [ ] Prometheus `/metrics` (requests, scan times, cache sizes, active readers).
- [ ] A log view in the admin page for the last 1,000 lines.

**F7.4 — Security review (P1, S)**
- [ ] Before anything is exposed more widely, review:
  - CSP and security headers;
  - cookie flags;
  - upload checks (zip bombs, path traversal);
  - EPUB script sandboxing in the web reader;
  - rate limits beyond sign-in.

### F8 Clients

**F8.1 — Offline web reading (P1, M)**
- [ ] The web app installs as a PWA. Chosen books are stored in the browser for offline
  reading, and progress queues until the server is back. This matters for laptops and for iPads
  without the app.

*Desktop:* doesn't apply: the desktop keeps its own books on disk.

**F8.2 — Share to Monterrey (P1, S)**
- [ ] On iOS and Android, "Share → Monterrey" on an EPUB or CBZ uploads it to the server's
  Uploads library (admins), using V1.5's resumable uploads.

*Desktop:* doesn't apply: files are opened or dropped on the window.

**F8.3 — More than one server (P2, M)**
- [ ] The app can sign in to several servers and switch between them. Each server keeps its own
  downloads and outbox (they're already scoped by account).

*Desktop:* its own work, not yet a story: the desktop signs in to one server.

**F8.4 — E-ink and small extras (P2, S each)**
- [ ] An e-ink mode: no animations, pure black on white, full refresh on page turn.
- [ ] A "Continue reading" home-screen widget on Android and iOS.
- [ ] Split View and Stage Manager on iPad.

*Desktop:* doesn't apply.

**F8.5 — Translations (P2, M)**
- [ ] All interface text moves into translation files (ARB for Flutter, i18next for web), with
  English first.

*Desktop:* web text comes through the shared pages. The native menus and dialogs are its own
work.

**F8.6 — Desktop app (see [desktop/plan.md](../../desktop/plan.md))**
- [ ] The Linux packages are done (SD4.1). Windows and macOS builds, and updates, follow there.

---

## Suggested order

1. **Safety first:** V1.1 backups, V1.2 disk, V1.7 library access (S each). After these,
   sharing with a friend is safe.
2. **Sharing the manga library from the Pi:**
   - V1.5 resumable uploads;
   - A1.3 home and away addresses (done);
   - A1.2 Android builds;
   - V1.8 invite links.
3. **Reading:** V1.6 and A1.5 bookmarks and footnotes, A1.4 spreads in the app, V1.3 comic
   speed.
4. **Library completeness:** V1.4 CBR, F2.1 series, F3.2 on deck.
5. **Device coverage:** A1.1 real devices, A1.6 downloads (done), A1.7 phones and accessibility.
6. **Full-featured:** F5.1 OPDS and F5.2 KOReader (others' apps become clients cheaply), F2.2
   to F2.4 metadata, F3.1 search inside every book, F6.1 read aloud, then the rest by priority.

## Open questions

- **iOS distribution:** pay for the Apple Developer account, or rebuild weekly (A1.2)?
- **Main server:** is it the Pi (library on its drive) or the VPS (library in a bucket)? This
  decides whether F7.1 matters and where backups go.
- **CBR:** a shared Rust library or Go's own reader (V1.4)?
- **Metadata sources:** which are acceptable to call from the server? Each sends titles or ISBNs
  out of the house, which the plan's "no data leaves this machine" rule needs to allow per
  source.
- **Licence:** the repository has no licence. One is needed before publishing an AUR package,
  a Flatpak, or the code.
