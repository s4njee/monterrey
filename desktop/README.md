# Monterrey Desktop

A small EPUB, PDF and comic reader for Linux, with macOS and Windows previews. Open files from
your disk and keep reading offline without an account. A Monterrey server is optional for sharing
and sync. Monterrey can open a PDF if you know its password. It asks again when you reopen
the PDF and does not save the password. DRM removal and encrypted comic archives are not supported. See
[plan.md](plan.md) for goals and milestones, and [ADR 0005](../docs/adr/0005-desktop-toolkit.md)
for why it's Tauri.

**Size budget: 20 MB** for the binary and every installer bundle (`make desktop-size`). Desktop builds of
the web app (`npm run build -- --mode desktop`, or `macos`) leave out what only a browser asks for.
The universal macOS binary holds two copies, one per chip, and each is measured on its own.
The tested Linux release candidate was 12.9 MB before packaging, with installers of 8.1–8.9 MB.

## Layout

| Folder | What it is |
|---|---|
| `core/` | `monterrey-core`: the library (EPUB, PDF, CBZ, CBR), local state, the local API, and the server client and sync (`server.rs`, `remote.rs`, `discovery.rs`) |
| `pictures/` | `monterrey-pictures`: decoding and scaling comic pages and covers, compiled for speed while the core is compiled for size |
| `app/` | `monterrey-desktop`: the Tauri shell (`monterrey://` protocol, dialogs, drag and drop, the keychain, the menu bar, windows and their state, single instance) |
| `tools/size-check.sh` | Fails if the binary or a bundle is over budget |
| `tools/perf-check.sh` | Benchmarks EPUB resume, PDF and comic first pages, memory and cleanup across repeated opens |
| `tools/linux-packages.sh`, `tools/flatpak.sh` | Build the release `.deb`, `.rpm` and Flatpak in Docker |
| `packaging/` | The `.desktop` file, AppStream metadata, third-party notices, the Arch `PKGBUILD` and the Flatpak manifest |
| `spike/` | The D0 prototypes (Tauri and gpui), kept for reference |

The desktop app shares the web reader and serves the library API over `monterrey://localhost`.
Local PDFs are indexed by the bundled PDF.js worker and opened through bounded reads from the
Rust core. The worker and its rendering assets ship with the app.

Desktop EPUB pages run with scripting disabled. They can load assets from the open book and the
bundled reader fonts, and links within the publication stay usable offline. The shell handles library
operations separately. [Linux publication smoke test](spike/pdf/README.md#publication-isolation-smoke-test)

For local EPUB, CBZ, CBR, CB7 and CBT files, the reader allows up to 8,192 entries, 64 MiB per entry
and 2 GiB of expanded data per archive. Image folders have the same page count and byte limits.
EPUB and comic metadata reads are limited to 8 MiB per document. CBR and CB7 require unencrypted
archives with a decompression dictionary no larger than 64 MiB. CBR must be a single volume. Raster images can
contain up to 24 megapixels, with no side longer than 16,384 pixels. If an archive exceeds a limit,
open a smaller volume or a copy with smaller images.

Desktop-only endpoints are under `/api/local/`.

| Endpoint | Does |
|---|---|
| `GET /api/local/speech` | Linux: the voices of the computer's speech service (Speech Dispatcher), for read aloud. WebKitGTK gives pages none; elsewhere the page uses the system's voices itself |
| `POST /api/local/speech` `{text, voice?, language?, speed}` / `DELETE /api/local/speech` | Says one sentence and answers `{done}` once it has been said or stopped; stops what is being said |
| `POST /api/local/pick-files` | Native Open dialog, with results published to the desktop Opened panel |
| `POST /api/local/pick-folder` | Native folder dialog, with the scan outcome published to the Opened panel |
| `GET /api/local/open-events` | Retained open results and any pending navigation for this window |
| `POST /api/local/open-events` / `DELETE /api/local/open-events` | Acknowledges navigation or dismisses results through a batch number, respectively |
| `GET /api/local` | Library folders, book counts, and source availability |
| `GET /api/books`, `GET /api/home`, `GET /api/collections` with `?folder=<id>` | Limits the desktop view to a library folder and its nested books, or to a saved filter with `filter:<id>`. Book results also support format, tag, series and status filters. |
| `POST /api/local/files` `{paths}` | Adds files by path |
| `POST /api/local/folders` `{path}` | Adds a folder and scans it |
| `GET /api/local/news`, `POST` `{url, every, keep}`, `PUT` and `DELETE …/<id>`, `POST …/<id>/now` | Feeds that become books: `every` is `day` or `week`, `keep` 1 to 30 issues |
| `GET /api/local/updates`, `PUT` `{check}` or `{dismiss}`, `POST …/now` | Whether there's a newer release: turns the daily check on, closes a version's notice, or asks now |
| `POST /api/local/library/csv` with `{query}` | Asks where to save, then writes the books of a listing's query as CSV |
| `DELETE /api/local/folders?folder=<id>` | Removes a folder from the library without deleting files or reading state |
| `POST /api/local/rescan?folder=<id>` | Rescans one registered folder, or all folders if the id is omitted |
| `PUT` / `DELETE /api/local/books/<id>/metadata` | Edits or resets the local metadata and cover overlay without changing the source |
| `POST /api/local/books/<id>/hide` | Hides a local book without deleting the file or its reading state |
| `GET /api/local/catalog/facets`, `GET` / `PUT /api/local/catalog/searches` | Lists available tags and series, and reads or updates saved searches |
| `GET /api/local/start`, `PUT` `{start}` | What a start without files opens: `book`, `library`, `gutenberg`, or `null` for what was open last time |
| `GET /api/local/storage`, `DELETE /api/local/storage/<id>` | Where each part of the data and cache folders is and how much room it takes; clears a cache (`pages`, `web-covers`, `gutenberg-catalog`) or deletes the search index (`text`) or the kept originals of changed files (`originals`), and nothing else |
| `GET /api/local/copies`, `POST` `{books, preset, pattern}`, `POST …/preview`, `…/stop`, `…/folder` | Copies books to the folder picked last: `same`, `cbz`, `epub`, `small-epub`, `azw3` or `pdf`, named by a pattern of `{title}`, `{author}`, `{series}`, `{number}` and `{year}`. One job at a time |
| `GET /api/local/text`, `POST` | Whether searching inside books is on, how many are read and which couldn't be; turns it on |
| `GET /api/local/text/search?q=` | Books with the words inside, and up to three places in each. Takes the filters of `/api/books` |
| `GET /api/local/books/<id>/file`, `POST`, `DELETE` | Which edited details the EPUB or CBZ doesn't have, or why it can't take them; writes them into it; puts the original back |
| `POST /api/local/library/backup`, `/restore`, `/reveal` | Opens the native save or open dialog, or shows the book in the file manager |
| `GET /api/local/server` | Server account, connection state, last sync, changes waiting |
| `GET /api/local/server/discover` | Servers found on the network (mDNS) |
| `POST /api/local/server/sign-in` `{address, away?, name?, username, password}` | Signs in with the device flow, trying home then away; the token goes to the keychain. Another server already signed in to is kept for later |
| `PUT /api/local/server/addresses` `{away}` | Sets or clears the away address (Tailscale, a tunnel), then picks whichever answers `/healthz` first |
| `POST /api/local/server/switch` `{key}` | Uses another of the accounts signed in to (`others` in the status). Each keeps its books, shelves, downloads and unsent changes |
| `POST /api/local/server/sign-out` | Revokes the token and forgets the server's books (downloads stay), then goes on with the server used before, if any |
| `POST /api/local/server/sync` | Syncs now |
| `POST /api/local/server/password` `{current, new}` | Changes the account's password, then signs this computer back in (the server signs out every device) |
| `GET /api/local/server/devices`, `PATCH` and `DELETE .../devices/{id}` | The account's devices and browsers; renames one, or signs another one out |
| `POST /api/local/server/downloads` `{id}` | Queues a server book (202); the download thread fetches it and links it to the server's id |
| `GET /api/local/server/downloads` | The queue, the bytes downloads take, the storage limit, and why the queue is waiting |
| `GET /api/local/server/downloads/{id}/progress`, `POST .../{id}/cancel`, `/pause`, `/resume` | A book's place in the queue (`downloading`, `queued`, `paused`, `failed`, `none`), or changes it |
| `POST /api/local/server/downloads/next` `{id, count?}` | Queues the next books (3) in the book's series that aren't finished |
| `POST /api/local/server/downloads/remove-finished` | Deletes the downloaded copies of finished books |
| `PUT /api/local/server/downloads/limit` `{limit}` | Sets the storage limit in bytes (0: none); finished books go first, oldest finished first |
| `DELETE /api/local/server/downloads/{id}` `{confirmPath}` | Deletes only the managed downloaded copy at the confirmed path |
| `GET` / `PUT` / `DELETE /api/local/koreader` `{url, user, password, create?}` | The KOReader sync server for books on this computer. The password's MD5, all its protocol sends, goes to the keychain |
| `GET /api/me/tracker`, `GET /api/me/tracker/search`, `PUT` / `DELETE /api/series/{id}/tracker` | Passed on to the signed-in server, which sends finished volumes to AniList |
| `GET` / `PUT /api/me/kindle`, `POST /api/books/{id}/kindle` | Passed on to the signed-in server, which emails its own copy of the book |
| `GET /api/books/{id}/koreader`, `POST` | Where KOReader was in the book, and sending your place there. A server book's is asked of the server |

Data lives in the app data folder (`~/.local/share/dev.monterrey.desktop/` on Linux):
`library.json`, `state.json`, `covers/`, and for a server `server.json` (account without the
token, the server's book list, the sync queue), `servers.json` (the same for the other servers
signed in to) and `downloads/`. The token is in the system
keychain (Secret Service on Linux, so GNOME Keyring or KWallet). Extracted CBR pages and scaled comic pages are in the
cache folder (`~/.cache/dev.monterrey.desktop/`).

### Library folders and backups

Plain text, Markdown and HTML files open as books with chapters. MOBI, AZW, AZW3, PRC and FB2 books
need [Calibre](https://calibre-ebook.com) on this computer, which turns them into EPUBs; the original
is never changed. A Calibre library's series, tags, ratings and covers are read from its folder.
**Your reading** saves and adds a reading history as a Goodreads-style CSV.

While Monterrey is open, registered folders are checked every two seconds. Missing mounts keep
their book references until the source reconnects. **Book actions** lets you edit metadata or a
cover, reveal the original, or hide the book. Explicitly opening a hidden source makes it visible again.

**Details in the file…** writes edited titles, authors, series and tags into an EPUB or CBZ. Everything
else in the file is copied as it is, the new file is read back before it takes the old one's place, and
the original is kept in `originals/` in the data folder, so it can be put back. The book keeps its id,
place, highlights and notes. Nothing is written unless you ask for it there.

Comics are dated and named as a Monterrey server does it: from ComicInfo.xml, a `197406 ` date at
the start of the name, a year in brackets, or the date of another issue in the same series. An
archive holding several dated issue folders, such as `198602 X-Factor v1 001/`, is listed as one
book per issue. Empty comic files, like the placeholders the Marvel chronology keeps, aren't
listed, but the dates in their names and folders date the comics they stand for. A library with
dated comics shows a row of decades above the shelf. When folders hold two copies of one issue, the
library lists one: the copy you've opened, else the one with more pages, then the larger file.

Local books have series pages, a home page, filters, reading lists (with CBL import), a diary and
statistics, answered by the same API as a server's (`desktop/core/src/browse.rs` and
`personal_api.rs`). A folder's kind decides whether it shows series: comics and manga do, books
don't. Lists of local books stay on this computer.

Choose **Back up library…** on the Library screen to export or restore a ZIP. It contains the
catalog, reading records, edits, saved searches, and covers. It refers to original files by path
and does not contain the books themselves, server credentials, or the sync queue. Back up the
book files separately and reconnect them at the saved paths when restoring. Import merges records
using their timestamps rather than replacing the whole profile. It reads archive versions 1 and 2
and writes version 2.

### Saved filters as libraries, and lists

**Open as library** beside a saved filter in **Filters** shows just the books it finds, with their own
home page, collections, series, decades and search. **Browse library** lists saved filters beside your folders. The books are looked up
each time, so new ones appear by themselves. Deleting the filter deletes no books.

**Export this list as CSV…** in the same panel saves the books shown, with their authors, series, tags,
status, collections and file. Words that a spreadsheet would run as a formula get a `'` in front.

### Commands without a window

```
monterrey --add <file or folder>…    Add books to the library without opening them
monterrey --list [--json] [file]     List the library as CSV, or as JSON
monterrey --export-notes [file.md]   Write every highlight and note as Markdown
monterrey --backup <file.zip>        Save a library backup
```

They need no display, so a scheduled job can run them, and work while the app is open. A list or
export goes to the terminal when no file is named; a file that is there is replaced. Books on
private shelves stay out of lists and notes while the shelves are locked. The exit code is 0 when
everything worked, 1 when something didn't, and 2 for a mistake in the command.

### Sharing this computer's books

Monterrey Desktop doesn't serve its books to other devices. To read them on a phone or in a
browser, or to share them, run the Cafe server on this computer or another one that can read the same folders:

1. Follow the [quick start](../README.md#quick-start), with the folder that holds your books as
   `/path/to/your/books`. The server only reads it, so the desktop can keep using the same folder.
2. Open `http://localhost:8080`, make the admin account, and add the folder as a library.
3. In the desktop, choose **Server** in the library and sign in at that address. A book in both
   places is recognised by its contents and listed once; its place, highlights and notes start to sync.
4. Invite other people from **Admin → Readers**. Each has their own reading history, and you choose
   which libraries they see.

What you've edited or grouped on the desktop (titles, covers, collections of books that are only
here) stays on it. Before you open the server to the internet, read
[deploy.md](../deploy.md#security-limits). Share only books you have the right to share.

## Build and run

Needs Rust (stable), Node (for `web/`), and WebKitGTK 4.1 on Linux (`webkit2gtk-4.1` on Arch).

```bash
make desktop-run ARGS=path/to/book.epub
```

```bash
make desktop-test
```

The core tests include a checked-in [offline reader fixture set](core/tests/fixtures/README.md).
CI also requires the larger `make sample-library` corpus. To smoke-test a different directory with
a small selection of EPUBs and comics, set `MONTERREY_SAMPLE_LIBRARY` to that directory and run
`cargo test -p monterrey-core --test sample_library reads_the_sample_library` from `desktop/`.

`make desktop-perf` runs the Linux reader performance suite. It uses the Middlemarch sample EPUB
and generated PDF and comic fixtures. Fixture generation needs Python, Pillow and `rar`. Use
`desktop/tools/perf-check.sh --case epub` to run just the EPUB benchmark, or set `PERF_RESULTS` to write
the raw samples to a JSON file. See [Performance checks](PERFORMANCE.md) for the measurements and limits.

```bash
make desktop-bundle
```

```bash
make desktop-size
```

`make desktop-run` builds `web/dist` first, because the app embeds it at compile time. With no
arguments it opens Project Gutenberg by default or restores an existing session. Files and
folders on the command line are added and the first readable book opens. If the app is already
running, it opens them instead. The library’s **Opened** panel lists successes and failures from
the command line, native picker, menu and drag and drop. The reader links back to the panel, which
keeps results in every window until you dismiss them or quit. [Packaged open smoke test](tools/open-smoke-linux.sh)

### Project Gutenberg gallery

Choose **Project Gutenberg** from your library or the **Go** menu. The featured shelf is built
in. Title search downloads the [official machine-readable catalog](https://www.gutenberg.org/ebooks/offline_catalogs.html)
on first use and searches it on your computer. Later searches can use the saved catalog without a connection.

Gallery covers load as they come into view from the [Project Gutenberg generated-files mirror](https://www.gutenberg.org/MIRRORS.ALL)
and share Monterrey’s image cache. Missing covers and covers that haven’t been cached when offline
use a title-and-author placeholder. Downloaded books can use the cover embedded in the EPUB.

Choose **Read** to download a title’s EPUB and open it in the usual reader. Monterrey keeps the
EPUB in its desktop profile and adds it to **My library**, so it can reopen it without downloading
again. Like other original book files, these EPUBs are not included in the library backup ZIP.

The reader works with Tab, Shift+Tab, Enter and Escape. In **Select passage**, choose an EPUB
paragraph or select words with Shift and the arrow keys, then Tab to Highlight, Note or Search.
With Orca in browse mode, use the paragraph picker and the labelled controls. In **Reading settings**,
comics and PDFs have Zoom in, Zoom out and Reset zoom. Tab to the page area and use the arrow keys
to pan after zooming. [Installed Orca smoke test](tools/orca-smoke-linux.sh).
More about screen readers: [docs/accessibility.md](../docs/accessibility.md).

**Read aloud** (R) reads an EPUB or a PDF with text, marks each sentence and turns the pages. On Linux
it uses the computer's speech service, Speech Dispatcher: install `speech-dispatcher` with a voice such
as `espeak-ng` if the button says there is no voice. macOS and Windows use the system's voices. An EPUB
with recorded narration plays that instead. WebKitGTK plays sound and film through GStreamer, so a format
that stays silent needs its GStreamer plugin.

Open **Settings** from the library header, **Edit → Settings** on Linux and Windows,
or **Monterrey → Settings** on macOS. Use Ctrl+, (Cmd+, on macOS) from any screen.
The Aa panel links directly to Reading. Search for a setting such as “font size,”
then select a result to focus its control. Escape closes Settings and returns focus.

**Library & Startup** sets what Monterrey opens with: what was open last time, the last book you
read, your library or Project Gutenberg. It also sets the order shelves open in and the size of
covers. In **Reading**, choose what the mouse wheel and the arrow keys do where a book has pages to
turn. **Accessibility → Motion** stops page slides and fades even when the system allows them.

**Storage & Sync** lists what Monterrey keeps on this computer: where it is, how much room it takes,
and whether backups and sync include it. Comic pages, covers from the web and Project Gutenberg's
catalog are caches, made again when they're needed. **Clear…** says what goes before it does. If a
setting can't be saved, a notice says so, and the change lasts until you close the window.

A library search looks at titles, authors and series. It can also look **inside the EPUBs and PDFs on
this computer**: turn that on under a search's results, or in Storage & Sync. Monterrey then reads your
books in the background, once each, and keeps their words in a file on this computer. The file isn't in
backups or sync, and deleting it in Storage & Sync turns the search off. Kindle books need Calibre, as
for reading them.

**Save copies…** appears when you choose books on a shelf, and **Save a copy…** in a book's details. Pick a
folder, a drive or an e-reader that shows up as one, how the files are named, and what to save: the
files as they are, comics as CBZ, or books converted by Calibre for another reader. Files already there
are never replaced, and each copy is read back to check it. A copy cut short leaves nothing under the
book's name.

In **Appearance**, choose Follow system, Paper, Paper Night, or Slate. You can build
a named palette from any built-in theme, preview it before applying, and import
or export a palette as JSON. **Use Paper** restores the built-in light theme.
Custom app palettes stay on this device.

**Reading** sets the default page colour independently of the app theme. Choose
**Follow app** to switch between light and dark pages with the app, or pick an
explicit page palette. In **Aa**, picking a page colour saves it for that book on
this device. **Use reading default** clears the override. For comics, PDFs, and
fixed-layout EPUBs, colour and warmth affect the surround without tinting the
original artwork. PDF **Page text** uses the chosen page colours.

### Catalogs from other servers

Choose **Catalogs** from the **Go** menu to browse, search and download from any server with an
OPDS address. What was checked, on 23 December 2026 in the Linux app with the generated sample
library:

| Server | Address to add | Sign-in | Browse, search, covers | Download and read | Progress |
|---|---|---|---|---|---|
| Kavita 0.9.2 | The OPDS URL in your user settings | The key in the address | ✅ | ✅ EPUB and CBZ | ✅ |
| Komga | `/opds/v1.2/catalog` | Email and password | ✅ search finds series | ✅ EPUB, PDF and CBZ | ✅ comics and PDFs |
| Komga | `/opds/v2/catalog` | Email and password | ✅ | ✅ EPUB, PDF and CBZ | — not in its feed |
| Calibre 7.6 | `/opds` | Digest, its default | ✅ | ✅ EPUB, PDF and CBZ | — not in its feed |

- **Signing in:** a name and password (Digest where the catalog offers it, else Basic), a token,
  or a password swapped for a token, as OPDS Authentication 1.0 describes. A password is sent only
  after the catalog asks for one, and only to the catalog's own address. Signing in on the
  catalog's web page isn't supported.
- **Keys in addresses:** passwords, tokens, and addresses with a key in them (Kavita's, or
  `?token=`) are kept in the system keychain. Files, links, lists and backups have the host and a
  stand-in for the key. Without a keychain they last until you quit. An address counts as having a
  key when part of it isn't an ordinary catalog word (`desktop/core/src/opds/keys.rs`).
- **Comics without downloading:** **Read** opens a comic whose catalog streams pages (Kavita, and
  Komga's `/opds/v1.2/catalog`), from the page you'd reached there. Pages come as you turn, with
  spreads, direction and zoom as for any comic. Your place is kept on this computer,
  and Kavita is asked not to move its own unless you choose **Send place to Kavita**. **Download to keep** adds the file to your library
  and carries your place and view over. Bookmarks, notes and statistics need the downloaded copy.
- **Your place in Kavita:** the page of a book downloaded from Kavita has **Your place in Kavita…**.
  It shows both places, then sends yours or takes Kavita's. Nothing moves on its own. In a comic or
  PDF that's the page; in an EPUB it's the file of the book you're in, because that's all Kavita
  keeps. A book downloaded before this came needs opening from its catalog once more.
- **Filters and shelves:** a catalog's filters show as buttons above its books, and grouped shelves
  such as Komga's **Keep Reading** each get a heading. Shelves you've opened three times or more
  come first on the catalog's front page, remembered on this computer.
- **A new key:** choose **Change address**. The catalog's name and downloads stay.
- **From an earlier version:** addresses move to the keychain the first time it starts. Library
  backups you saved before then may still have a key in them, so make a new key if you've shared one.

When you're signed in to a Cafe server, the page suggests that server's own catalog first, with the
address and your user name filled in.

The feeds these servers sent, with keys replaced, are test cases in [design/opds](../design/opds/).

### News feeds

**News feeds…** on the Catalogs page subscribes to an RSS or Atom feed, by its address or its
website's. Every day or every week, while the app is open, what is new becomes an EPUB in the library,
with a chapter for each article and a series for the feed. It keeps 3 to 30 issues and deletes older
ones, but never one that's being read or has highlights or notes. Only the feed is asked for: pictures
are left out, and many feeds hold only the start of each article, with a link to the rest. Unsubscribing
keeps the issues there are. Subscriptions are in `news.json` and issues in `news/` in the data folder;
library backups have neither.

### Newer releases

**Settings → Library & Startup → Updates** can ask GitHub once a day whether there's a newer release,
or only now. The daily check is off until the reader turns it on; then the library says when there's
a newer version, with a link to it. Nothing is downloaded or installed. GitHub learns the computer's
address, not the app's version or anything about the library. The choice and the last answer are in
`updates.json` in the data folder. Test builds ask `MONTERREY_RELEASES_URL` instead, if it's set.

### Manga and comics

Choose **Manga and comics** from your library, or **Manga** in the **Go** menu. The page is the same
on the web and in the app, where the server supplies it.

**Comics to keep** come first: public-domain and openly licensed comics, each shelf with its licence
and source. **Download** adds one to your library, in the profile's `free-comics/` folder. The list
is built in, from [`design/free-comics.json`](../design/free-comics.json), and every comic on it was
opened and checked by hand. Downloads from the Internet Archive must match the size and checksum
recorded then. **Follow** on a series still being published marks its new issues. A downloaded CBZ
carries its author, source and licence in its ComicInfo. A PDF is kept as it came.

**Manga and webtoons** follow, grouped by the service that offers them free and legally. **Read free
on …** opens the series on that service, in your browser. Monterrey doesn't download or show any of
their chapters.

That list is built in too, from [`design/manga-free.json`](../design/manga-free.json). Covers come from
[AniList](https://anilist.co), load as they come into view, and share the image cache with the
Gutenberg gallery. Missing covers and covers not yet cached when offline show the title instead.
Pick your country on the page to hide services that don't offer free chapters there. Monterrey
never looks it up from your address. **Follow** pins a series to the top. These aren't checked for
new chapters, since that would mean scraping the publisher's site.

**Sources and their terms (checked 7 and 21 December 2026).** A source is offered in one of three
ways: **Download** (public domain or openly licensed, from a site that allows it), **Link** (opens on
the publisher's site), or **Not offered**.

| Source | Official | Free reading | Regions | API for other apps | Mode |
| --- | --- | --- | --- | --- | --- |
| [MANGA Plus](https://mangaplus.shueisha.co.jp/terms/eng/) (Shueisha) | Yes | First and latest few chapters | Most countries; check the service for yours | Undocumented; the terms neither allow nor forbid other apps. They expect that other sites link to it without asking | Link |
| [VIZ Shonen Jump](https://www.viz.com/shonenjump) | Yes | Latest three chapters of current series | 10 countries: US, CA, GB, IE, AU, NZ, ZA, PH, SG, IN | None. The [terms](https://www.viz.com/terms) welcome links that imply no endorsement and use no VIZ logos, characters or frames, and forbid automated retrieval | Link |
| [K MANGA](https://kmanga.kodansha.com/) (Kodansha) | Yes | First chapters, plus a daily free ticket per series | US, Japan and others since 2024–2025; no current official list | None | Link |
| [WEBTOON](https://www.webtoons.com/en/terms) | Yes | Most episodes; the newest cost coins | Worldwide (English site) | None; the terms license content for personal use on your own devices | Link |
| [Tapas](https://tapas.io/) | Yes | Free episodes; the newest may cost ink | Worldwide | None | Link |
| [Comikey](https://comikey.com/tos/) | Yes | Some free chapters | Not checked | None. The terms forbid crawling its comics and say nothing about links | Not offered yet: a link is possible once its regions are checked |
| [MangaDex](https://api.mangadex.org/docs/2-limitations) | No: mostly fan translations | Everything | Worldwide | Documented, non-profit only | Not offered: official chapters there are links to the services above |
| [Internet Archive](https://archive.org/developers/) | Uploads by anyone | Varies | Worldwide | Documented | Download, for single books checked by hand, all printed before 1931. Uploaders set the rights metadata, so its collections aren't listed |
| [Pepper&Carrot](https://www.peppercarrot.com/en/about/index.html#credits) (David Revoy) | Yes | Every episode | Worldwide | [Documented](https://www.peppercarrot.com/0_sources/); CC BY 4.0 | Download and follow |
| Digital Comic Museum, Comic Book Plus | Public domain archives | Golden and Silver Age comics, after a free sign-up | Worldwide | None | Not offered: downloads need an account, and the rights can't be checked by hand |
| Manga Library Z | — | — | — | — | Not offered: closed November 2024 |

VIZ's regions come from its FAQ as reported elsewhere; VIZ's own page wasn't reachable. Shonen
Sunday is assumed to match. Until a series has its own `url` in the list, its card opens the
service's search for the title where that search works (VIZ, WEBTOON, Tapas), or the service's
front page (MANGA Plus, K MANGA). Run [`tools/manga-covers.py`](../tools/manga-covers.py) after
adding series to fill in their AniList ids and cover addresses. Publishers' pages are never
scraped, and their APIs are never used without a written yes.

### Desktop typography

The desktop controls keep the existing text sizes and add large print up to
64 px. Text size is separate from **View** zoom and fixed-page fit and zoom.
In **Aa → Customize**, preview spacing, line width, or padding and use
**Apply adjustments** to change the book. An individual reset restores the
inherited value. **Publisher typography** keeps the supported author properties
and still lets you scale the text. Readium can limit overrides in vertical
layouts and for some scripts. It does not remove all publisher styles.

The **Reading** settings set device defaults. **Aa** changes the current book.
**Reading presets** preview which fields will be copied before you apply them.
For PDFs, the supported text controls change **Page text** only. Scans do not
gain searchable text from these controls, and comic artwork stays unchanged.

Under **Reading → Local fonts**, import a single-face `.ttf` or `.otf` file up to
12 MiB. Fonts are copied to the desktop profile without a system installation.
These fonts, desktop typography settings, and presets stay on the device.
Missing families use bundled or system fallback fonts.

Choose **Search Google Fonts** beside the EPUB font picker in **Aa** or
**Settings → Reading**. Search works offline and needs no API key. Download a
family once to use it offline on this device. Aa changes the current book,
while Settings changes the reading default. Downloaded families can be removed
under **Local fonts**.

The shipped family index matches the public Google Fonts catalog against pinned
[Google Fonts source files](https://github.com/google/fonts). To refresh it, run
`python3 desktop/tools/update-google-fonts.py`. It includes matching open-source
single-face files that fit the 12 MiB local font limit.
The [desktop Google Fonts smoke](tools/google-fonts-smoke.js) checks a real
download, book and default scopes, and reuse after a network-disabled restart
with the [isolated typography probe](TYPOGRAPHY-QA.md).

The reader controls fade after a short idle pause without moving the page. Move the pointer or
press a key to bring them back. In comics and PDFs, Home and End go to the first and last page.
Press G or click the page number to jump to a page. Use `+` or `=`, `−`, and `0` to zoom the page
in, zoom out, or reset. The modified View menu shortcuts still zoom the whole window.

In any format, press **B**, choose the bookmark icon, or open **Sidebar → Bookmarks**.
Choose **Add bookmark** to save the current place. Move to another place and add another
bookmark for the same book. Click a bookmark to return to it, **Name** it, or remove it from the
list. A marked page shows a sign in its corner.
Bookmarks and the notes on a page are kept in `state.json`, are included in library backups, and
sync with the server's copy of the book. Those of a book that is only on this computer stay here.
Bookmarks and page notes from before they synced are sent the first time the app syncs.

Right-click or double-click a word in an EPUB or a PDF with selectable text to look it up. In an
EPUB, **Look up** is still available after selecting a word or short phrase. If you have added
dictionaries, their meanings show in a panel over the page, offline. Otherwise macOS opens its
Dictionary app, and Linux and Windows open Wiktionary in your default browser. Monterrey
does not send text just because you opened the context menu or double-clicked a word.

Add dictionaries in **Settings**: StarDict archives (`.zip`, `.tar`,
`.tar.gz`, `.tar.bz2`, `.tar.xz`) or the `.ifo` file beside its others. **Translate** opens a
selection in Google Translate, DeepL or Bing in your browser, and asks the first time.
Turn on **Keep words I look up** to review them as flash cards on the **Words** page, or export
them to a CSV file for Anki. Words stay on this computer and are included in library backups.

Use **Sidebar** to switch between **Pages**, **Quotes**, **Notes**, and **Bookmarks**. Select text
and right-click **Quote** to save a highlight. Clicking a saved quote returns to
its passage. Quotes and notes sync for books that are also on your server. For other books they
stay on this computer. Each list says which. They are included in library backups.
[Desktop quote design and storage](QUOTES.md)

To write a note, right-click a selection and choose **Add note**, or choose
**Note on this page** in the Notes tab. You can edit, remove, or export saved
notes there. **Notes** in the library's header lists every book's highlights and notes, with search,
filters by book and colour, and **Export all**.

Open CBZ, CBR, CB7, or CBT from **File → Open**, or use **File → Open Image Folder** for a
folder of page images. The reader’s **Previous comic** and **Next comic** buttons move through
local comics in the parent folder in natural order. Each title keeps its own position.

While a manga or comic is open, choose **View → Manga Reading Direction → Right to Left**.
This reverses page-turn controls and spread order for that book. Choose **From the Comic**
to follow the comic’s metadata again, or **Left to Right** to override it.
**Thumbnails** jumps to a page. Reading settings remember the comic’s layout, direction, fit and
zoom. CB7 supports unencrypted stored, LZMA and LZMA2 archives. CBT uses uncompressed TAR.

For a local comic, open **Aa → AI Upscale → Waifu2x 2×**. The first use offers a verified,
platform-specific download of the [Waifu2x engine and CUNet weights](https://github.com/nihui/waifu2x-ncnn-vulkan/releases/tag/20250915).
They stay in Monterrey’s local data folder and are not bundled with the app.
Monterrey shows the original immediately, then upscales the current JPEG, PNG or WebP
page offline with denoising disabled. Once it finishes, it prepares one page ahead in the
same direction as the reader’s next-page control, including right-to-left mode.
Processed images use the normal local page cache, and the comic itself never changes.
Switch **AI Upscale** off in Aa to return to the original and stop background work.

In a PDF, press T or open **Contents** for the nested outline or a numbered page list. Press
Ctrl+F (⌘F on macOS) to find text and jump to a highlighted match. You can select and copy
text from a text PDF. Press S or choose **Page text** to read it as flowing text in your
reading font, page by page, with a screen reader or by eye. Image-only scans have no searchable text unless they already contain an
OCR layer. Unlocked PDFs get a small first-page cover in the library. Password-protected PDFs
do not get a cached cover.

Opening a folder on its own takes you to that folder’s shelf. Press Enter on the focused
**Continue** link to resume the last-read book in that folder, or use **Browse library** to
switch to another folder or all books. The first-run **Open File** and **Add Folder** choices
work without signing in or connecting to a server. [Offline folder smoke test](tools/folder-smoke-linux.sh)

**Library folders** shows each folder’s book count and offers **Rescan** and **Remove**.
An unavailable source keeps its catalog entries and reading history. Reconnect it before
rescanning. **Remove** only forgets the folder in Monterrey, without deleting its files.
[Packaged mount check](tools/library-folder-smoke-linux.sh)

Window sizes, the zoom level and the open windows are kept in
`windows.json` in the data folder.

Open PDFs with File → Open, drag and drop, or `monterrey path/to/document.pdf`. The first open
checks page sizes and metadata, and the app keeps your reading position in its local library.
Password-protected files prompt for a password instead of indexing their contents in the library.
[Packaged PDF smoke test](#checking-the-installed-linux-release)

Help ▸ Keyboard Shortcuts (Ctrl+/) lists the shortcuts. On KDE the app turns off the global-menu
GTK module for itself (it crashes muda's menu bar), so the menu bar is in the window.

### Profile recovery

Your library, reading data, server configuration and window settings are saved in four
versioned JSON files. Data from the unversioned 0.1.0 format is read as-is and gets a
schema version on the next successful save. Monterrey refuses to open a profile from a
newer version without modifying it.

If a file can't be read, Monterrey shows the affected filename and offers to restore its
previous saved version, when available. Restoring leaves the unreadable file as
`*.json.broken` if there isn't one already. Quit and reopen Monterrey to use the restored
profile. If a save fails while you're working, the warning stays visible until that file
can be saved again. Free up space or fix the data folder's permissions, then repeat the change.

The [packaged Linux profile smoke test](tools/profile-smoke-linux.sh) takes a pre-versioning
0.1.0 `.deb` followed by the new `.deb`, both built with `--features pdf-spike` for test
instrumentation. It runs offline and uses a disposable filesystem to test an actual full disk.

### After a crash

After an unexpected exit, Monterrey starts in the library and explains why it did not
restore the previous windows or open files supplied at launch. It keeps your saved reading
positions. If the book you were reading is no longer at its saved location, the library opens
instead and its **Opened** panel says which book it was.

`monterrey.log` stays in the desktop data folder, beside `state.json`. It keeps at most
128 KiB of recent diagnostic events, does not include book paths or credentials, and is
never uploaded. The [offline packaged crash check](tools/crash-smoke-linux.sh) tests
unexpected exits and renderer recovery in an isolated Linux container.

## Distribution

### Licences and notices

The [MIT licence](../LICENSE) applies to Monterrey's own code. Desktop packages also install
[third-party notices](packaging/THIRD_PARTY_NOTICES.txt) and the [native UnRAR terms](packaging/UnRAR-license.txt).
The combined notices cover the Rust dependency graph across the desktop targets, the web bundles,
vendored code and PDF assets, and the bundled fonts. Exact release source archives for MPL-licensed
crates are listed in the notices. Libraries supplied by the operating system are not bundled in Monterrey.

After changing desktop dependencies, regenerate the notices from the repository root and review the diff.

```bash
npm --prefix web ci
cargo install --locked --version 0.9.3 --features cli cargo-about
cargo fetch --locked --manifest-path desktop/Cargo.toml
python3 desktop/tools/third-party-notices.py
```

CI checks that the file is current and runs `cargo deny --offline --locked check licenses` from `desktop`.
The pinned upstream texts missing from the npm tarballs are in [license-sources](packaging/license-sources/sources.json).

### Windows preview

On Windows 11 x64, install stable Rust (MSVC), Node.js 26, and the Visual Studio C++ build tools
with the Windows SDK. Tauri's MSI build also needs the optional VBSCRIPT Windows feature.
From the repository root in PowerShell, run:

```powershell
.\desktop\tools\windows-package.ps1
```

The unsigned MSI is written to `desktop/target/x86_64-pc-windows-msvc/release/bundle/msi/`.
The [Desktop Windows preview workflow](../.github/workflows/desktop-windows.yml) runs the same
build and the Rust tests.
It uploads an artifact without modifying the macOS and Linux release workflow.

The MSI uses the installed Evergreen WebView2 runtime. If it is missing, the installer tries to
download the bootstrapper. On a disconnected PC without WebView2, install Microsoft's x64
[Evergreen Standalone Installer](https://developer.microsoft.com/en-us/microsoft-edge/webview2/#download)
before running the MSI. The reader itself does not need the internet for local books.

On a clean Windows 11 VM, install the MSI, disconnect the network, and copy the
[reader fixtures](core/tests/fixtures/) to a folder with spaces and non-ASCII characters in its name.
Open an EPUB, a PDF, a CBZ, and a CBR through Explorer's **Open with** picker, first with
Monterrey closed and then while it is running. Confirm the existing window receives the next
book and only one `monterrey.exe` process is running. Turn a page, close and reopen the app,
then check that it restores the book and the position. Also check drag and drop, a PDF scan,
and keyboard navigation with Narrator. An unsigned preview may prompt under SmartScreen.

### GitHub desktop releases

**Desktop packages** builds the Linux x86_64 `.deb`, `.rpm`, Arch and Flatpak installers and a
universal macOS `.dmg` for every change to the desktop. **Desktop Windows build** builds the
`.msi`. Both run as downloadable workflow artifacts. The `.deb` and `.rpm` use the Ubuntu 22.04
build environment from `make desktop-packages`.

The desktop ships with the rest of Cafe: one `v<version>` tag builds every platform and drafts
one release ([Release workflow](../.github/workflows/release.yml)). The version comes from
`desktop/Cargo.toml` and `app/pubspec.yaml`, which `tools/release/version.sh` keeps in step:

```bash
tools/release/version.sh set 1.1.0                 # both files
tools/release/publish.sh --dry-run v1.1.0-rc.1     # what would be published
tools/release/publish.sh v1.1.0-rc.1               # publish main and tag it
```

A candidate tag (`-rc.N`) keeps the packages' own version digits-only (`1.1.0`) and shows the
full version in the About box. The draft holds every file, `SHA256SUMS` and a GitHub build
attestation for each file. Reruns refresh the draft. Published releases are left intact.

To sign with GPG as well, configure `DESKTOP_RELEASE_GPG_PRIVATE_KEY` as a GitHub Actions secret
containing the armored OpenPGP private key, `DESKTOP_RELEASE_GPG_PASSPHRASE` if it is protected, and
the public fingerprint as the Actions variable `DESKTOP_RELEASE_GPG_FINGERPRINT`. The release then
also holds signed Linux packages (the RPM carries an embedded signature), a detached `.asc` beside
each, and `SHA256SUMS.asc`. Without the key the release relies on checksums and attestations. Do
not put the private key or passphrase in the repository.

Before installing a signed release, compare the key's fingerprint with the one supplied by the
maintainer, and verify with only that key in the verification keyring:

```bash
gpg --dearmor --output cafe-release.gpg cafe-release-key.asc
gpgv --keyring "$PWD/cafe-release.gpg" SHA256SUMS.asc SHA256SUMS
sha256sum --check --ignore-missing SHA256SUMS
```

Without Apple signing secrets, the macOS preview is ad-hoc signed for local testing.
For a Developer ID build, set the repository secrets `DESKTOP_APPLE_CERTIFICATE` (base64
encoded `.p12`), `DESKTOP_APPLE_CERTIFICATE_PASSWORD`, `DESKTOP_APPLE_SIGNING_IDENTITY`,
`DESKTOP_APPLE_ID`, `DESKTOP_APPLE_PASSWORD` (app-specific password), and
`DESKTOP_APPLE_TEAM_ID`. The job verifies the app’s notarization ticket before uploading.
[Tauri macOS signing and notarization](https://v2.tauri.app/distribute/sign/macos/)

### Generate the production backlog

Open work now lives in the single [backlog.md](../backlog.md). This script wrote the
[archived desktop backlog](../docs/legacy/desktop/backlog-prod.md) and still writes a separate
`desktop/backlog-prod.md`, so move anything useful from a new run into the main backlog.

Run the command below from the project root with `uv` installed and `ANTHROPIC_API_KEY` set.

```bash
uv run --script desktop/tools/generate-prod-backlog.py
```

For a file containing the raw key, add `--api-key-file ~/.config/anthropic`. The script uses
Claude Fable 5.2 to review the current desktop checkout and shared reader, then saves the result
to `desktop/backlog-prod.md`. `--max-budget-usd` sets the SDK's approximate stopping threshold
(default $8). Pass `--force` to replace an existing backlog after a successful run.

### Linux packages

| Package | Build | Output | Size |
|---|---|---|---|
| `.deb`, `.rpm` | `make desktop-packages` (Docker, Ubuntu 22.04) | `target/packages/` | 8.9 MB each |
| Arch (`monterrey-desktop-git`) | `cd packaging/arch && makepkg -si` | the package, installed | 8.8 MB |
| Flatpak (`dev.monterrey.Monterrey`, GNOME 51) | `make desktop-flatpak` (Docker) | `target/packages/monterrey.flatpak` | 8.1 MB |

- **`.deb` and `.rpm`.** These are built on Ubuntu 22.04 so they need only glibc 2.34. A binary
  built on CachyOS needs 2.39 and won't start on Debian 12. `make desktop-bundle` is the quick
  build for this machine only.
- **Tested.** All four formats opened, advanced and resumed offline on both X11 and Wayland in the
  Linux release-candidate matrix. The packages register EPUB, PDF, CBZ and CBR for **Open With**
  without taking over an existing default reader. [Installed package matrix](RELEASE_NOTES.md#linux-install-matrix-pkg-1)
- **Arch.** The `PKGBUILD` builds the latest commit from GitHub. `MONTERREY_GIT=file://$PWD/../../..
  makepkg -si` builds this checkout's current branch instead. The repository would need to be
  accessible to AUR users before the recipe could be published there.
- **Flatpak.**
  - The build reads the last commit (git), not the working tree.
  - The GNOME runtime and SDK are downloaded once into `~/.cache/monterrey-tmp/flatpak`.
  - To install the bundle: `flatpak install --user target/packages/monterrey.flatpak`.
  - File and folder selection use the host desktop portal. The other Linux packages use GTK's
    native chooser directly.
  - The sandbox can read and write your home folder, `/media`, `/run/media` and `/mnt`, where
    library folders live. It also gets the network (for the server) and the keyring.
  - Flathub would also need Cargo and npm sources listed in the manifest, and a domain to back
    the app ID.
- **Shared files.** All packages use the same `.desktop` file in `packaging/`. Its
  `Exec=monterrey %F` line passes the selected files to the reader. Arch and Flatpak
  also install the shared AppStream metadata. All packages ship the project licence and
  third-party notices, including the terms for the built-in UnRAR decoder.
- **No AppImage.** It would have to bundle WebKitGTK (70+ MB).

### macOS package

On a Mac with Xcode, Rust installed through rustup, and Node, build the universal disk image with
`bash desktop/tools/macos-package.sh`. The script installs both macOS Rust targets, builds the
WKWebView frontend, and checks the disk image and each chip's copy of the executable against the 20 MB limit. The
image is under `desktop/target/universal-apple-darwin/release/bundle/dmg/`.

The bundle declares macOS 15.0 as its minimum and includes Apple Silicon and Intel slices. It
keeps a single frontend under `Contents/Resources/web`, with the compatibility build of PDF.js
and the offline fonts and PDF assets. Finder can hand EPUB, PDF, CBZ, and CBR files to the app.

The script defaults to ad-hoc signing for local testing. Distribution outside the Mac App Store
uses a Developer ID Application identity and Apple notarization. Set `APPLE_SIGNING_IDENTITY`
and configure the Tauri notarization credentials for a release. [Tauri macOS disk images](https://v2.tauri.app/distribute/dmg/) · [Apple notarization](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)

To test the packaged reader with fixture files, build with
`bash desktop/tools/macos-package.sh --features pdf-spike`, then run
`bash desktop/tools/macos-smoke.sh <disk-image> <fixture-directory>`. The fixture directory
contains `book.epub`, `guide.pdf`, `comic.cbz`, and `comic.cbr`. The smoke test launches the
bundled app through Launch Services and uses a scratch profile. Use the default build for the
disk image you distribute.

Verified on macOS 26.6.2 with a cold PDF launch, warm EPUB, CBZ, and CBR launches, a PDF
byte-range check in WKWebView, and PDF page restore under Rosetta. The production disk image
is 11.7 MB. The EPUB's last-opened time didn't change during that check, because the script opened
the next file as soon as text showed. The reader records an opening when it's ready to turn pages,
a moment later. The script now waits for that (not run on a Mac since).

### Performance budgets

```bash
make desktop-perf
```

Builds a measuring release binary in `target/perf`, then reports start-up to the last-read page,
frames per second while turning pages, and memory at rest, failing if one is over budget
(`PERF_FIRST_PAGE_MS`, `PERF_MIN_FPS` and `PERF_MEMORY_MB` change the budgets).

### Checking the installed Linux release

Run the same four-format smoke test as CI against an unsigned production `.deb` from
`make desktop-packages`, without the `perf` or `pdf-spike` features.

```bash
desktop/tools/release-smoke-linux.sh desktop/target/packages/Monterrey_0.1.0_amd64.deb
```

Docker builds the test environment first, then installs and runs the package with networking
disabled. The test opens the synthetic EPUB, CBZ, solid CBR and PDF, verifies rendered content,
advances, quits with Ctrl+Q, and relaunches without a file argument to check that page two resumes.
A WebKit driver runs only in the container, outside the packaged app. The normal profile endpoint
must work, and both debug logging and performance test endpoints must return HTTP 404.
Pass `--reader-keys` to also check idle controls, ebook-frame input, page and zoom shortcuts,
and the jump dialog on the packaged reader. Pass `--bookmarks` to check adding, restoring and
removing bookmarks across app restarts. Pass `--desktop-notes` to check the EPUB lookup notice,
the system browser handoff, and cancelling and saving Markdown in the native file chooser.
The test browser records the synthetic lookup URL without accessing the internet.
Pass `--pdf-features` to check PDF outlines and page lists, selectable text and search,
scan messages, password prompts across a restart, and the cached covers.
Pass `--comic-features` to check the new archives and image folders, sibling navigation, page
geometry, thumbnails and saved view settings, and AVIF, BMP and unsupported-image handling.
Pass `--catalog-features` to exercise metadata filters, native backup save and restore, folder
watching, and hiding without deleting a source file.

### Checking a debug build by hand

Debug builds run the JavaScript file named by `MONTERREY_DEV_SCRIPT` in the page, and accept
`POST /api/local/dev-log` (printed to the terminal). Point `XDG_DATA_HOME` and `XDG_CACHE_HOME`
at a scratch folder to keep your own library out of it:

```bash
XDG_DATA_HOME=/tmp/m/data XDG_CACHE_HOME=/tmp/m/cache MONTERREY_DEV_SCRIPT=turn.js cargo run -p monterrey-desktop -- book.epub
```

`desktop/tools/input-start-smoke.js` tries the wheel and arrow keys in the comic it's started with.
Started again without files, it prints the page it opened on, to check the startup choice in
`windows.json` or a book that has moved. `two-windows-settings-smoke.js`, started without files,
changes settings in two windows at once. `text-search-smoke.js` turns on the search inside books and opens
a match; its header says which books to start it with. So does `copies-smoke.js`, which saves
copies of every book to a folder. `saved-filter-smoke.js`, `file-details-smoke.js` and
`news-smoke.js` try a saved filter as a library, writing details into a file, and a news feed.

To smoke-test Settings, use `desktop/tools/settings-smoke.js` as the absolute
`MONTERREY_DEV_SCRIPT` path and open `desktop/core/tests/fixtures/epub3.epub`
in a disposable profile. After `SETTINGS_READY_FOR_SHORTCUT` appears in the
terminal, press Ctrl+, (Cmd+, on macOS). The script checks the live Settings
dialog, native menu dispatch, search focus, reader and library controls,
restoring focus, and native zoom, then prints `SETTINGS_PASS`.

To smoke-test catalogs, prepend a `globalThis.catalog` line to a copy of
`desktop/tools/catalogs-smoke.js` as its first lines describe, and start the app with that script, a
scratch profile and an unlocked keychain. It adds the catalog (trying a wrong password first when
there is one), opens the shelves you name, checks that the key never reaches the page, and
downloads a book, or reads a comic by its pages and then keeps it, before printing `CATALOGS_PASS`.

To smoke-test Gutenberg, run the debug build with no arguments and the absolute path to
`desktop/tools/gutenberg-smoke.js` as `MONTERREY_DEV_SCRIPT`. It searches the live catalog,
checks that covers appear before an EPUB is downloaded and load on scroll, downloads one EPUB,
checks the reader and library, and returns to the gallery before printing
`GUTENBERG_PASS`. Quit normally and reuse the scratch profile without a network connection
to verify the cached catalog and EPUB. In that second run, prepend
`globalThis.gutenbergOffline = true;` to a copy of the smoke script.

For themes, use `desktop/tools/theme-smoke.js` as `MONTERREY_DEV_SCRIPT` and open
the local EPUB, fixed-layout EPUB, PDF, and comic fixtures listed in the script.
When the native Export palette dialog appears, save the JSON to a scratch location.
For restart verification, prepend `globalThis.themeReopen = true;` to a copy of
the script and launch with the same scratch profile. Run
`node web/e2e/desktop-appearance.mjs http://localhost:5173` against Vite for the
light/dark and increased-contrast matrix, forced-colour keyboard focus, custom
palette previews, and appearance changes across two windows.

For typography, launch a scratch debug profile with `desktop/tools/typography-smoke.js`
as `MONTERREY_DEV_SCRIPT` and the five fixture files listed at its top. When prompted,
pick `web/public/fonts/Newsreader.ttf` in the native font chooser. Resize the app
below 850 px after `EPIC4_RESIZE_NARROW` and to 1400 px after `EPIC4_RESIZE_WIDE`.
After `EPIC4_PASS interactive`, quit normally and reopen the same profile with no
files and `globalThis.typographyReopen = true;` prepended to the script. The probe
checks the original passage, note, and settings on restart without a server. To
check inheritance across native windows, start a fresh profile with just
`typography.epub` and `desktop/tools/typography-scope-smoke.js` as the dev script.

Use the [installed typography probe](TYPOGRAPHY-QA.md) to repeat the interactive
and offline-restart checks on Windows or macOS without changing the live library.
The same guide covers the manual screen-reader and physical iPad checks.

The [EPUB fidelity comparison](EPUB-FIDELITY.md) records paired desktop and web
screenshots for MathML, SVG, mixed-direction Arabic, vertical Japanese, footnotes,
and fixed layout on Linux.

### Checking sync against a server

`core/tests/server_sync.rs` signs in to a real server as this computer and as a second device.
It checks EPUB text locators and PDF page locators both ways, authenticated PDF ranges,
downloads, automatic linking, settings, and sign-out. A third case has the test admin create a
user, then changes its password, signs a device out, and has the server revoke this computer,
which must ask to sign in again without losing the server's books. `core/tests/downloads.rs`
runs the download queue, next in series, the storage limit and away addresses against a fake
server, so it needs no setup. The real-server cases are
skipped unless
a server is given. Run one locally with at least one EPUB and one PDF and a test admin
(`MONTERREY_ADMIN_USER`, `MONTERREY_ADMIN_PASSWORD`), then:

```bash
MONTERREY_TEST_SERVER=http://127.0.0.1:18080 MONTERREY_TEST_USER=… MONTERREY_TEST_PASSWORD=… cargo test -p monterrey-core --test server_sync
```

With a second such server in `MONTERREY_TEST_SERVER_2`, it also tries moving between servers.

The [installed server smoke test](tools/server-formats-smoke-linux.sh) takes a `pdf-spike` test
package. It checks that a server PDF renders before download and again from the indexed local
copy, and that the desktop EPUB navigator finds text despite a conflicting page progression.
Older servers that don't advertise a PDF revision and byte size keep the unavailable message.

For the physical iPad acceptance check, use the same server account and a reflowable EPUB with
distinct paragraphs. Use a different font size on each device. Advance to a recognizable sentence
on the iPad, wait for sync, and open the book on Desktop. Choose **Jump** if prompted, then verify
the same sentence is visible. Advance to a different sentence on Desktop and repeat in reverse.
This device check is separate from the automated second-device test.

`core/tests/manifest_parity.rs` compares every EPUB of a server with what the desktop makes of the same
file: contents, positions, languages, direction and word counts. `make parity-test` runs it.

### Checking parity with the app

Before each release, check the **Where Cafe stands** table in [backlog.md](../backlog.md)
(story B2.2) by running the app and the desktop against one server:

1. Start a server from the release commit with the sample library, some dated comics, a PDF and
   a test admin, as for `server_sync` above. Run `server_sync` against it.
2. Install the app on a tablet or the emulator, and run the desktop in a scratch profile. To
   keep the test sign-in out of your keychain, start it with
   `DBUS_SESSION_BUS_ADDRESS=unix:path=/nonexistent`; it then signs in for that session only.
3. In both, find the server under **On this network** and sign in.
4. Read a few pages of an EPUB in the app. Open it on the desktop: it should open at the same
   page. Move on there and open it in the app again, which should offer **Jump**.
5. Open a server comic in both. On the desktop, choose a decade, then **In order** and **By
   series**; the counts should match `GET /api/books/decades` on the server.
6. On the desktop, download a book, stop the server, and open the book.
7. Update the table for anything that differs, and add a story for any new gap.
