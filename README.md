<div align="center">

<img src="docs/brand/icon-rounded-256.png" alt="Cafe icon: a cup of coffee seen from above" width="128" height="128">

# Cafe

**A calm, private home for your ebooks, comics and manga.**<br>
Run a small server where your books already are, then read them on your phone, tablet, computer
and web browser, and pick up exactly where you left off.

[![CI](https://img.shields.io/github/actions/workflow/status/s4njee/cafe/ci.yml?branch=main&style=flat-square&logo=github&label=CI)](https://github.com/s4njee/cafe/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-b5532b?style=flat-square)](LICENSE)
[![Self-hosted](https://img.shields.io/badge/self--hosted-Docker%20%C2%B7%20amd64%20%C2%B7%20arm64-2496ED?style=flat-square&logo=docker&logoColor=white)](#quick-start)
[![Formats](https://img.shields.io/badge/reads-EPUB%20%C2%B7%20PDF%20%C2%B7%20CBZ%20%C2%B7%20CBR-6F4E37?style=flat-square)](#what-it-reads)
[![No tracking](https://img.shields.io/badge/accounts%20%C2%B7%20ads%20%C2%B7%20tracking-none-2ea44f?style=flat-square)](#principles)
<br>
[![iOS and iPadOS](https://img.shields.io/badge/iOS%20%26%20iPadOS-15%2B-000000?style=flat-square&logo=apple&logoColor=white)](app/README.md)
[![Android](https://img.shields.io/badge/Android-7.0%2B-3DDC84?style=flat-square&logo=android&logoColor=white)](app/README.md)
[![Web](https://img.shields.io/badge/web-any%20modern%20browser-4A6FA5?style=flat-square&logo=googlechrome&logoColor=white)](#quick-start)
[![Desktop](https://img.shields.io/badge/desktop-Linux%20%C2%B7%20macOS%20%C2%B7%20Windows-FCC624?style=flat-square&logo=linux&logoColor=black)](desktop/README.md)
[![OPDS](https://img.shields.io/badge/OPDS-1.2%20%C2%B7%202.0%20%C2%B7%20PSE-8A3324?style=flat-square)](#works-with-your-other-reading-apps)
[![Last commit](https://img.shields.io/github/last-commit/s4njee/cafe?style=flat-square&color=2ea44f)](https://github.com/s4njee/cafe/commits/main)

[Why Cafe](#why-cafe) ·
[The apps](#the-apps) ·
[Highlights](#highlights) ·
[Cafe or Kavita?](#cafe-or-kavita) ·
[Quick start](#quick-start) ·
[Tech stack](#tech-stack) ·
[Development](#development) ·
[Roadmap](#roadmap)

<br>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/reader-dark.webp">
  <img src="docs/screenshots/reader-light.webp" alt="Persuasion open on two facing pages in Cafe's reader on an Android tablet" width="900">
</picture>

<sub>Jane Austen's <i>Persuasion</i>, from <a href="https://standardebooks.org">Standard Ebooks</a>, on an Android tablet held sideways.
The page follows your system's light or dark mode, and so does this picture.</sub>

</div>

---

## Why Cafe

Most reading apps want your books in their store, your notes in their cloud, and your reading
habits in their analytics. Cafe is for the books you already own, kept on hardware you already
have.

- **Your library, your hardware.** A small server runs on a home computer, a NAS, a Raspberry Pi
  or a rented server, next to the folder your books are in. Files are read in place and never
  changed.
- **Every screen you read on.** The same library, place, highlights and notes on a phone, a
  tablet, a laptop and any web browser.
- **Made for reading.** Book typography, two pages side by side on a wide screen, page colours
  and warmth for night reading, and controls that step out of the way.
- **Comics and manga as first-class books.** Spreads, right-to-left reading, a vertical strip
  for webtoons, and one book per issue for long runs.
- **Works offline.** Downloaded books open anywhere, in the apps and in the browser, and what you
  do offline is sent when you're back.

Code name: **Monterrey**, which is the name you'll still see in the code, commands and settings
(`MONTERREY_*`).

## The apps

| App | What it is | Runs on | Status |
|---|---|---|---|
| [**Server**](server/) | Indexes your folders, syncs everyone's reading, serves the web reader and an OPDS catalog | Docker on Linux, amd64 and arm64 | ![daily use](https://img.shields.io/badge/-in%20daily%20use-2ea44f?style=flat-square) |
| [**Web reader**](web/) | The library and all three readers in a browser, bundled into the server | Any modern browser | ![daily use](https://img.shields.io/badge/-in%20daily%20use-2ea44f?style=flat-square) |
| [**Phone and tablet app**](app/) | Flutter and Readium, with downloads, offline reading and sign-in at home or away | iPhone, iPad, Android | ![from source](https://img.shields.io/badge/-build%20from%20source-e6a700?style=flat-square) |
| [**Desktop**](desktop/) | A small reader that also works on its own, with no server and no account | Linux; macOS and Windows previews | ![candidate](https://img.shields.io/badge/-release%20candidate-e6a700?style=flat-square) |

There is no release yet. The first one, with an installer for every platform on the releases
page, is planned in [backlog-v1.md](backlog-v1.md). Builds won't be store-signed: the guide will
show how to install each one.

## Highlights

### Pages that suit the screen

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/settings-dark.webp">
  <img src="docs/screenshots/settings-light.webp" alt="The reading settings panel beside the page: text size, five fonts, five margin widths, five page colours, warmth and brightness" width="100%">
</picture>

Two pages side by side when a tablet is held sideways or a window is wide, one when it's upright.
Choose from Literata, Newsreader, Source Serif 4, Atkinson Hyperlegible Next (designed for
readers with low vision) or the book's own font. Set the size, five widths of margin, page turns
or scrolling, and five page colours: Paper, Sepia, Dusk, Night, or Auto to follow your device. A
**warmth** slider takes the blue out of the page in the evening. Changes show live beside the page,
and your choices follow you to your other devices.

Pinch the page to change the text size, or press Ctrl with + or − (just + or − on the desktop). The
page stays at the same words. One book can have settings of its own: turn on **Use for this book only**.

A **reading ruler** dims all but one to five lines, and moves with a tap or the up and down keys.
Scrolled books and comics can scroll by themselves, at the speed you like. Pages can turn at once,
slide, or softly fade.

Cafe also respects your device: it follows the system text size until you choose your own, turns
off movement when you've asked for reduced motion, and keeps the screen awake for ten minutes
after the last page turn.

### A library that keeps itself tidy

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/library-dark.webp">
  <img src="docs/screenshots/library-light.webp" alt="The library: a Continue reading card for Persuasion above a shelf of classic novels" width="100%">
</picture>

Drop files into your books folder and they're in your library within seconds, with covers. Set up
as many libraries as you like in the browser, as **Books**, **Comics** or **Manga**, each from one
or more folders and shared with some readers or all of them, and browse one at a time or all
together. Shelves for Reading, Want to read and Finished, your own
collections, and a search that covers titles, authors, series and the full text of every EPUB and
PDF, with matching titles and names first and the matching passages shown. An unplugged drive doesn't wipe anyone's progress: a missing
file is kept, with its reading state, for 30 days.

### Book details beside the shelf

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/detail-dark.webp">
  <img src="docs/screenshots/detail-light.webp" alt="Book Detail for Persuasion beside the library: cover, author, pages, time left and the description" width="100%">
</picture>

On a tablet, a book's details open beside the library: pages, the time left, your quotes, the description and every chapter. Continue, download it for offline reading,
or open your bookmarks, notes and quotes.

### Comics and manga

- CBZ and CBR archives and PDFs, as single pages, two-page spreads or one long vertical strip.
- Manga reads right to left, with spreads the right way round, from the file's own metadata or a
  Manga library.
- Pinch or double-tap to zoom into a panel. **Read online** streams pages without downloading the
  whole issue.
- Long runs are split into one book per issue, labelled with the series, issue number and cover
  date. A comic library can be browsed by decade and year.
- **Manga and comics** lists public-domain and openly licensed comics to download, and links to manga
  that publishers let you read free on their own sites.

### Highlights, notes and bookmarks

Select text to **highlight** or underline it in colours you can name, and add a **note** with bold,
italics, lists, links and tags. In the app, a pencil
dragged over the text highlights it at once. Bookmark any page and name
the bookmark, add notes to a page, look up a word, and search inside the book. A library search looks
inside every book too; on the desktop you turn that on first. Highlights, notes and bookmarks sync
between the app, the web and the desktop, and a marked page shows a sign in its corner. **Notes** has
every note from every book on one page, with search and filters by book, colour and tag, and exports them
as Markdown or for Readwise. Bring in highlights from a Kindle or KOReader there, and let the desktop
keep a file of notes for each book in a folder, such as an Obsidian vault. Share a quote as text or as a
picture with its title and author, and have the library show a few past highlights each day.

### Find your way

Footnotes open over the page, and a **Back** button returns you after a link, a chapter or a search
result. Page numbers match the printed book when the file has them. Contents shows each chapter's page
and how long it takes to read. Tap a picture or a drawing to see it full screen, and tap the corner of the footer to
choose what it says: pages left, time left in the chapter or the book, the percentage, or nothing.

### Listen, or have it read to you

Choose **Read aloud** in an EPUB, or a PDF with text, and Cafe reads from the page you're on, marks each
sentence and turns the pages. Set the speed, the voice and a sleep timer. It uses the voices already on
your device and never one that needs a network, so no text leaves it. In the app it goes on with the
screen locked, with controls there and on your headphones. An EPUB with its own recorded narration plays
that instead, and sound and film inside a book play on the page.

Cafe is made to work with a [screen reader, by keyboard and in large text](docs/accessibility.md).

### Pick up where you left off

Your place, shelves, highlights, notes and collections stay in step between devices. If another
device has read further, Cafe asks whether to **jump there or stay**. At home, the app finds your
server on the Wi-Fi by itself. Add an **away address** (Tailscale or a tunnel) and it switches when
you leave home and back when you return. The app and the desktop can also be signed in to **several
servers**, showing one library at a time.

Downloads queue with progress, pause and resume, carry on in the background, and pick up after a
restart. Set a storage limit: finished books go first, and books you're still reading are never
removed. In the app, **Keep the next few ready** on a series, reading list, collection or shelf
downloads its next three unread books on Wi-Fi as you finish others.

On an e-ink reader, turn on **E-ink screen**: black on white, no animation, and the whole screen
redrawn every few pages. The app has a **Continue reading** widget for the home screen of a phone or
tablet.

### Open a book without a server

The app opens EPUB, PDF, CBZ and CBR files by itself: choose **Open a book** on the first screen, or
open or share one to Cafe from another app. Your place, notes and highlights stay on the device. Sign
in later, and an admin can add those books to the server with their notes.

### Share with family and friends

Each person gets their own account, shelves, places and notes, and sees only the libraries you
choose. Sign out a lost phone from any other device, reset passwords, and upload books from the browser.
The server backs up its database every night and stops uploads before the disk fills.

### Works with your other reading apps

Cafe serves an [OPDS](https://specs.opds.io/opds-1.2.html) catalog at `/opds`, in versions 1.2 and
2.0, with [OPDS-PSE](https://anansi-project.github.io/docs/opds-pse/specs/v1.0) page streaming for
comics. Apps such as KOReader can browse, search and download from your library, signed in with
your password or a catalog token you can revoke.

E-readers with KOReader can also send Cafe your place in a book. The book's page then offers to open
there. Nothing moves until you choose it.

**Send to Kindle** on a book's page emails an EPUB or PDF to your Kindle, once an admin has given Cafe a
mail server to send with.

**AniList**, off by default: once an admin has [set it up](deploy.md#finished-volumes-to-anilist), a reader can connect
their account under **Account** and choose series on their pages. Cafe then sends the number of the last volume or
chapter they finished there, and whether they're reading the series or completed it, and nothing else.

Cafe also reads other servers' catalogs, checked with
[Kavita, Komga and Calibre](desktop/README.md#catalogs-from-other-servers). An admin adds one on the
**Catalogs** page, and the web and the app browse it through your server, so its address, key and
password never reach a reader. Each reader's [permissions](deploy.md#readers-and-invites) count there
too. The desktop app adds its own, with no server.

### The desktop app

[Cafe Desktop](desktop/README.md) reads EPUB, PDF, CBZ, CBR, CB7, CBT and folders of images from
your computer with **no server and no account**, and syncs with your server when you connect one.
It can also browse and download free classics from Project Gutenberg, point you to manga you can
read free and legally, search inside every book, make a book of a news feed, save copies for a
reading device, and write edited details into EPUB and CBZ files. Packages are 8–9 MB.

## What it reads

| | Phone and tablet | Web | Desktop |
|---|:---:|:---:|:---:|
| EPUB, including fixed layout (picture books, illustrated editions) | ✅ | ✅ | ✅ |
| PDF | ✅ | ✅ | ✅ |
| Comics: CBZ and CBR | ✅ | ✅ | ✅ |
| Comics: CB7, CBT and folders of images | ✅ | ✅ | ✅ |
| Plain text, Markdown and web pages, as books with chapters | ✅ | ✅ | ✅ |
| MOBI, AZW3 and FB2, with [Calibre](https://calibre-ebook.com) installed | ✅ | ✅ | ✅ |

The phone and web readers get the last three from your server. The Docker image doesn't include
Calibre: [deploy.md](deploy.md#kindle-and-fb2-books) says what to do. Without a server, the app opens
EPUB, PDF, CBZ and CBR.

Cafe reads **DRM-free** files. It doesn't remove copy protection.

## Cafe or Kavita?

[Kavita](https://www.kavitareader.com) does much the same job, and does it well. Both read EPUBs, PDFs
and comics on your own server, give each person an account, and serve OPDS catalogs.

**Choose Cafe if** you want
- its own apps for iPhone, iPad, Android and the desktop, with downloads, offline reading and one place,
  set of highlights and notes on all of them;
- books set like books: chosen fonts, two pages side by side, warmth in the evening;
- a server for a small machine. It held 50 to 150 MB of memory with 2,000 books, where
  Kavita held 270 to 640 MB. Its web pages opened two to three times sooner. Kavita read new EPUBs in
  half the time and needs half the disk, since it doesn't search inside every book.

**Choose Kavita if** you want
- something many people have run for years. Cafe is new and has no release yet;
- to read in third-party apps made for it, such as Mihon and Paperback, or on a Kobo's own reader;
- a language other than English, which is all Cafe speaks;
- reviews, recommendations and details from the internet kept up for you, through its paid Kavita+.

[Measured beside Kavita](docs/kavita-comparison.md) has the numbers and how to repeat them. You can also
[run both](deploy.md#kavita-beside-cafe) on the same books, and
[move from Kavita](deploy.md#moving-from-kavita) with everyone's places, lists and ratings.

## Quick start

### 1. Run the server

Save this as `compose.yaml` in a new folder, and change `/path/to/your/books`:

```yaml
services:
  cafe:
    image: ghcr.io/s4njee/cafe:latest
    restart: unless-stopped
    user: "1000:1000"            # owns ./data and can read your books
    ports:
      - "8080:8080"
    volumes:
      - /path/to/your/books:/books:ro
      - ./data:/data
```

```bash
mkdir -p data && docker compose up -d
```

The image is for 64-bit Intel and ARM: a NAS, a Raspberry Pi 4 or 5, or a rented server. The same
file, with notes, is [docker/compose.yaml](docker/compose.yaml), and there are templates for
[Unraid, TrueNAS and Synology](deploy.md#nas-boxes).

It needs little: a machine with 2 GB of memory, such as a Raspberry Pi 4, and about 3 GB of disk for
the data of a library of 10,000 comics. [What a small machine needs](deploy.md#what-a-small-machine-needs)
has the measurements.

> [!NOTE]
> The image is published when the first release is tagged. Until then, build it from this
> repository: copy `.env.example` to `.env`, set `BOOKS_DIR`, and run `make up`.

### 2. Set up your library

Open <http://localhost:8080> and create the admin account. In **Admin → Libraries**, choose **Add
library**. Give it a name and a kind, **Books**, **Comics** or **Manga** (whose comics read right to
left), and add one or more folders that hold its books. Under **Advanced** you can choose which
kinds of file it lists, skip folders and files by pattern (`Extras`, `*.tmp.cbz`), stop watching
its folders, and leave it off Home or out of searches. A library can have its own cover, too. Each library is scanned straight away, and
**Edit** changes any of this later; books keep their reading history when folders are added or
removed. **Admin** also lists unreadable
files, resets passwords and signs out devices.

To let someone else in, choose **Admin → Readers → Invite someone** and send them the link. It works
once, and they choose their own name and password in a browser, the app or the desktop. You choose
which libraries they see, whether they may download books, add books or edit details, and the oldest
age rating they're shown.

### 3. Read everywhere

- **In a browser:** you're already there. **Install and read offline**, under **Account** (or
  **Admin**), says how to install Cafe as an app of its own, and **Keep for offline** on a book's
  page stores it in the browser. Both need https, or a browser on the server's own computer
  ([deploy.md](deploy.md#installing-from-the-browser-and-reading-offline)).
- **On a phone or tablet:** build the app with Flutter ([app/README.md](app/README.md)). It finds
  your server on your home network, so you only need to sign in.
- **On a computer:** see [Cafe Desktop](desktop/README.md).

To read away from home, put the server behind Tailscale, a Cloudflare Tunnel or a reverse proxy
with https. [deploy.md](deploy.md) covers a Raspberry Pi behind a tunnel and a rented server behind
Caddy.

<details>
<summary><b>Configuration</b></summary>

<br>

Every setting is an environment variable, described in [.env.example](.env.example) and
[server/internal/config](server/internal/config/config.go).

| Path in the container | What |
|---|---|
| `/books` | Your books, read-only. Libraries are picked from the folders in it (`MONTERREY_LIBRARY_ROOT`) |
| `/data/monterrey.db` | SQLite database: readers, books and reading state |
| `/data/backups` | Nightly database backups, 14 kept (`MONTERREY_BACKUP_INTERVAL`, `MONTERREY_BACKUP_KEEP`), and a copy from before each update that changes the database |
| `/data/covers`, `/data/cache` | Covers and resized comic pages, rebuilt on demand if deleted |

- **Libraries in settings:** `MONTERREY_LIBRARIES=Books=/books/Books,Comics=/books/Comics` fixes
  libraries in the environment instead (`;` between a library's folders). They show in Admin as set
  by the environment; their name and folders can't change there, but their kind and settings can.
- **Series and details:** comics and manga are grouped into series by their ComicInfo or file names.
  Admins, and readers they allow, can edit books' details in the browser; edits survive rescans and never touch the file.
- **Readers:** each has their own libraries, permissions to download, upload and edit details, and an
  optional [age limit](deploy.md#readers-and-invites). Invite links expire after 1 to 90 days.
- **Signing in:** a password, with a code from an authenticator app if you like, or an OpenID Connect
  provider such as Authentik, Authelia, Keycloak or Pocket ID
  ([how](deploy.md#single-sign-on)).
- **Private shelves:** any reader can choose a PIN and keep books or libraries out of home, search,
  history and statistics on all their devices [until they unlock them](deploy.md#private-shelves). The
  app can also ask for Face ID, a fingerprint or the device's passcode before it opens.
- **Uploads:** set `MONTERREY_UPLOADS_DIR=/data/uploads` to drop EPUB, PDF and comic files into
  Admin, or into **Account** for readers who may add books, up to 512 MiB each. They go in parts, and carry on after a dropped connection or a page
  reload. Duplicates are refused by fingerprint.
- **Moving in:** a Calibre library's series, tags, ratings and covers come with its folder.
  **Admin → Move from Kavita** brings readers, places, lists, ratings and notes from a copy of
  Kavita's database, and shows what matches first. **Your reading** saves and adds a reading history as
  a Goodreads-style CSV.
- **Scanning:** file watching picks up changes within seconds, and a full rescan runs every
  `MONTERREY_SCAN_INTERVAL` (6 hours) unless a library has its own interval. A big library is listed
  first, then its covers and searchable text fill in while you browse. A missing file is kept for `MONTERREY_MISSING_GRACE`
  (30 days).
- **Discovery:** the server announces itself as `_monterrey._tcp` over mDNS when it uses the host's
  network. Otherwise, add it in the app by address, such as `192.168.1.10:8080`.
- **Upkeep:** **Admin → Tasks and log** shows each scan, backup and clean-up with its last and next
  run, starts one now, and has the server's recent log. `/readyz` and an optional `/metrics` are for
  [monitoring](deploy.md#watching-the-server).
- **Backups:** `monterrey backup` and `monterrey restore` run from the same binary.
  `MONTERREY_BACKUP_COMMAND` [copies each backup off the machine](deploy.md#backups).
- **Updates:** **Admin** shows when a newer release is out and what changed. The desktop can too, once
  that's turned on in its settings. The server's database is backed up before a new version changes
  it, and put back if that fails. See [Updating](deploy.md#updating).
- **Text from scans:** an admin can have a scanned PDF's text read, under **Page text** in the
  browser. The Docker image has [Tesseract](https://github.com/tesseract-ocr/tesseract) for this,
  with English; [deploy.md](deploy.md#text-from-scanned-pdfs) says how to add languages.

</details>

<details>
<summary><b>KOReader's progress sync</b></summary>

<br>

Make a KOReader password under **Account → KOReader**. In KOReader, open **Progress sync**, set the
custom sync server to your server's address followed by `/kosync`, and log in with your Cafe username
and that password. Leave the document matching method on **Binary**: books are matched by their file,
so the e-reader needs the same file, such as one downloaded from Cafe's catalog.

The book's page on the web, in the app and on the desktop shows the place KOReader sent, with **Use
this place**. Places go one way: Cafe doesn't send its own place to the e-reader. For books that are
only on your computer, the desktop signs in to any KOReader sync server under **Settings → Storage &
Sync**, and can send its place there too.

</details>

<details>
<summary><b>OPDS and search</b></summary>

<br>

Add your server's address followed by `/opds` in a reader's catalog settings: `/opds/v1/` for older
clients and comic page streaming, `/opds/v2/` for OPDS 2.0. Sign in with your Cafe username and
password, or create a catalog token under **Account → Catalog access (OPDS)** and paste it as the
password. Tokens only work on the read-only catalog, and can be revoked under **Your devices**.

The catalog has your own shelves (Reading now, Want to read, Finished) and reading lists beside the
libraries, series and collections. In 1.2, a comic's page stream says the last page you read, for
apps that open there. For apps that don't, add `?marks=1` (`/opds/v1/?marks=1`) to see how far
you've read before each title: ◔ ◑ ◕, and ⬤ for finished. `tools/opds-check.py` checks both
versions against the published schemas.

For your own scripts, **Account → Tokens for scripts** makes a token for the [HTTP
API](server/api/openapi.yaml), read-only or read and write:

```bash
curl -H "Authorization: Bearer cafe_…" http://localhost:8080/api/books
```

Search runs on the server with [SQLite FTS5](https://www.sqlite.org/fts5.html). It indexes the text
of EPUBs and PDFs locally, with no outside service. Scanned PDFs and image comics match by their
details only, until an admin has a scanned PDF's text read under **Page text**.

</details>

## Principles

| | |
|---|---|
| **Private by default** | No Cafe account, no ads, no analytics. Your books, notes and reading history stay on your own hardware. Search indexes are built on your server. |
| **Your files, untouched** | Books are mounted read-only and never rewritten. Covers, page caches and indexes live beside the database and can be deleted and rebuilt. |
| **One design everywhere** | Page colours, fonts, margins, spreads and lookup rules come from shared design files ([design/](design/)) that generate code for every client, so the app, web and desktop agree. |
| **Offline first** | The app and desktop keep working without a connection and send what changed when it returns. |
| **Nothing lost quietly** | A missing file keeps its reading state, a removed library keeps everyone's history, and a newer device's place is offered, never forced. |
| **DRM-free only** | Cafe opens the books you own outright. It doesn't remove copy protection. |

## Tech stack

| Layer | Technology | Used for |
|---|---|---|
| Server | **Go 1.27**, [Readium go-toolkit](https://github.com/readium/go-toolkit), pure-Go [SQLite](https://gitlab.com/cznic/sqlite) | Indexing, sync, the HTTP API ([OpenAPI](server/api/openapi.yaml)) and OPDS, in one static binary on a distroless image |
| PDFs and AVIF | [PDFium](https://github.com/klippa-app/go-pdfium) and libavif as **WebAssembly** on [wazero](https://wazero.io) | PDF text, covers and pages, and AVIF comic pages, without C libraries in the image |
| Web | **React 19**, **TypeScript**, **Vite**, [Readium ts-toolkit](https://github.com/readium/ts-toolkit) | The library and the EPUB, PDF and comic readers |
| App | **Flutter** with [flutter_readium](https://pub.dev/packages/flutter_readium), [drift](https://drift.simonbinder.eu) | iOS and Android reading, an offline database, background downloads |
| Desktop | **Rust** and [**Tauri 2**](https://v2.tauri.app), PDF.js | A native shell around the shared web reader, with its own local library |
| Discovery | mDNS / DNS-SD | Finding the server on the home network |
| Design | [design/](design/) tokens, generated for Dart, TypeScript and CSS | One set of colours, type and reading rules for every client |
| Packaging | Docker multi-arch, `.deb`, `.rpm`, Arch, Flatpak, `.dmg`, `.msi` | Releases built by [GitHub Actions](.github/workflows/) |

## Repository

```
cafe/
├── server/      Go server: cmd/monterrey, internal/ (store, library, httpapi, comics, pdfdoc…)
│   └── api/     openapi.yaml, the HTTP API
├── web/         React + TypeScript web reader, bundled into the server image
├── app/         Flutter app for iOS and Android, phone and tablet
├── desktop/     Rust + Tauri desktop reader, its packages and release checks
├── design/      tokens.json and the shared reading rules: the source of truth for every client
├── docker/      Dockerfile, the published compose.yaml and NAS templates
├── tools/       go wrapper, token generator, fonts, sample library, deploy scripts
├── docs/        ADRs, brand, screenshots, spikes and the archived backlogs
├── backlog.md   all open work
└── backlog-v1.md   what's left before the first release
```

## Development

| Tool | Version | Notes |
|---|---|---|
| Go | 1.27 | Needed for `make server-dev`. For tests and checks, `tools/go` runs it in Docker when it isn't installed |
| Node | 26 | Web reader |
| Flutter | 3.50 (Dart 3.14) | App. Android needs the API 37 platform; iOS needs Xcode on a Mac |
| Rust | stable | Desktop, with the WebKitGTK 4.1 development packages on Linux |
| Docker | 29+ | Server image, and the clean-room CI run |
| Python | 3 with [Pillow](https://pypi.org/project/pillow/) | `make sample-library` builds its test books with it |

```bash
make sample-library   # download public-domain EPUBs and build EPUB, PDF and comic fixtures
make server-dev       # the server on :8080, serving web/dist if built; add the sample library in Admin
make web-dev          # Vite dev server, proxying /api to :8080
make app-run          # the app on a connected device or emulator
make desktop-run      # the desktop reader
make browser-test     # the readers in Chromium against a test server: phones, held places, every setting
make parity-test      # the server and the desktop agree on every sample EPUB
make test             # Go, web and Flutter tests (the Go tests need the sample library)
make web-accessibility  # WCAG 2.2 AA and keyboard checks of the web app in Chrome
make lint             # token check, go vet + staticcheck, tsc + oxlint, flutter analyze
make ci-local         # every CI job in fresh containers, against a clean checkout
```

`make help` lists everything. After editing [design/tokens.json](design/tokens.json) or the reading
rules, run `make tokens` to regenerate the Dart, TypeScript and CSS. Golden tests are pixel
snapshots that depend on the host's font rasteriser, so CI skips them: re-record with
`make app-goldens` after an intended visual change.

The design reference is in [design/paper-handoff](design/paper-handoff/README.md), and decisions are
recorded in [docs/adr](docs/adr/).

## Roadmap

The first release is about trust, not features: installers people can download, upgrades that keep
everything, and a reading loop that survives bad files, bad networks and expired sign-ins.

| Step | What it gives | Status |
|---|---|---|
| **1. Land and go green** | Every CI job passes on GitHub | Done |
| **2. One tag, one release page** | Server binaries and image, Linux packages, a `.dmg`, an `.msi`, an Android APK and an iOS `.ipa`, with checksums | Rehearsed with a draft `v1.0.0-rc.1`; Android signing is left |
| **3. The basic loop holds** | Upgrades, broken files, bad networks and expired sign-ins all end well | Under way |
| **4. Proven by use** | Real devices, a fortnight of daily reading, and one person who isn't the author | Next |
| **5. Written down, then tagged** | An install guide that matches the release, then `v1.0.0` | Next |

Every story is in [backlog-v1.md](backlog-v1.md). After that, [backlog.md](backlog.md) holds the
work toward a full-featured reader: series, reading lists, PDF highlights, and the same
reading tools on every client.

## Documentation

- **[docs/accessibility.md](docs/accessibility.md):** Cafe with a screen reader, by keyboard and in large text,
  and how it's checked
- **[deploy.md](deploy.md):** the server on a home machine, a Raspberry Pi behind a Cloudflare
  Tunnel, or a rented server behind Caddy, plus backups and troubleshooting
- **[app/README.md](app/README.md):** building and using the phone and tablet app
- **[desktop/README.md](desktop/README.md):** installing, building and checking the desktop reader
- **[server/api/openapi.yaml](server/api/openapi.yaml):** the HTTP API
- **[docs/kavita-comparison.md](docs/kavita-comparison.md):** scans, memory and reading, measured beside
  Kavita on the same books
- **[docs/adr](docs/adr/):** why Readium, the web reader, the server core, sync and the desktop
  toolkit were chosen

## Contributing

Bug reports and ideas are welcome as [issues](https://github.com/s4njee/cafe/issues). Please
open one instead of a pull request: [CONTRIBUTING.md](CONTRIBUTING.md) explains why.

## License

Cafe's own code is under the [MIT License](LICENSE). Included dependencies and assets keep their own
terms: see the [desktop third-party notices](desktop/packaging/THIRD_PARTY_NOTICES.txt). The bundled
fonts are under the SIL Open Font License (`app/assets/fonts/*-OFL.txt`). The screenshots show
public-domain books from [Standard Ebooks](https://standardebooks.org); sample books are downloaded,
not committed.

<div align="center">
<br>
<img src="docs/brand/icon-rounded-256.png" alt="" width="32" height="32"><br>
<sub>Made for reading the books you own.</sub>
</div>
