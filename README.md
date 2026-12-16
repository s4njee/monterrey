<div align="center">

<img src="docs/brand/icon-rounded-1024.png" alt="Cafe icon: a cup of coffee seen from above" width="128" height="128">

# Cafe

**A calm, private home for your ebooks, comics and manga.**<br>
Read the books you own on your phone, tablet, computer and web browser, and pick up exactly where you left off.<br>
<sub>Code name: Monterrey, which is the name you'll still see in the code, commands and settings.</sub>

[![CI](https://github.com/s4njee/cafe/actions/workflows/ci.yml/badge.svg)](https://github.com/s4njee/cafe/actions/workflows/ci.yml)
[![Desktop release](https://github.com/s4njee/cafe/actions/workflows/desktop-release.yml/badge.svg)](https://github.com/s4njee/cafe/actions/workflows/desktop-release.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-b5532b)](LICENSE)
[![Self-hosted](https://img.shields.io/badge/self--hosted-Docker-2496ED?logo=docker&logoColor=white)](#running-your-own-server)

[![iOS and iPadOS](https://img.shields.io/badge/iOS%20%26%20iPadOS-15%2B-000000?logo=apple&logoColor=white)](app/README.md)
[![Android](https://img.shields.io/badge/Android-7.0%2B-3DDC84?logo=android&logoColor=white)](app/README.md)
[![Web](https://img.shields.io/badge/web-any%20modern%20browser-4A6FA5?logo=googlechrome&logoColor=white)](#running-your-own-server)
[![Linux desktop](https://img.shields.io/badge/desktop-Linux-FCC624?logo=linux&logoColor=black)](desktop/README.md)

[![Formats](https://img.shields.io/badge/reads-EPUB%20%C2%B7%20PDF%20%C2%B7%20CBZ%20%C2%B7%20CBR-6F4E37)](#what-it-reads)
[![Flutter](https://img.shields.io/badge/Flutter-02569B?logo=flutter&logoColor=white)](app/)
[![Go](https://img.shields.io/badge/Go-00ADD8?logo=go&logoColor=white)](server/)
[![React](https://img.shields.io/badge/React-20232A?logo=react&logoColor=61DAFB)](web/)
[![Rust](https://img.shields.io/badge/Rust%20%2B%20Tauri-000000?logo=rust&logoColor=white)](desktop/)
[![Readium](https://img.shields.io/badge/rendering-Readium-8A3324)](https://readium.org)

[Features](#what-you-can-do) · [Screenshots](#a-look-inside) · [Get started](#get-started) · [Run a server](#running-your-own-server) · [For developers](#for-developers)

</div>

---

## What is Monterrey?

Monterrey is a reading app for the books you already have. Put your DRM-free ebooks, PDFs
and comics in a folder, run the small Monterrey server on a computer at home (or a Raspberry
Pi, or a rented server), and read them anywhere:

- 📱 **On a phone or tablet**, with the Monterrey app for iPhone, iPad and Android.
- 🌐 **In any web browser**, with nothing to install.
- 💻 **On a computer**, with the Monterrey desktop app. It also works on its own, without a
  server or an account, for the books on your computer.

Your reading position, highlights, notes and shelves follow you from one device to the next.
Your books and your reading history stay on your own hardware: there's no Monterrey account,
no ads and no tracking.

## A look inside

Monterrey comes in two looks: **Paper**, a warm light theme, and **Coffee**, a dark theme in
near-black coffee tones for reading at night. It follows your device's light or dark mode,
or you can pick one. These screenshots are from the app on an Android tablet.

<table>
  <tr>
    <th width="50%">Paper (light)</th>
    <th width="50%">Coffee (dark)</th>
  </tr>
  <tr>
    <td><img src="docs/screenshots/library-light.webp" alt="The library in the light theme: a Continue reading card for Persuasion above a shelf of classic novels"></td>
    <td><img src="docs/screenshots/library-dark.webp" alt="The library in the dark coffee theme"></td>
  </tr>
  <tr>
    <td colspan="2" align="center"><sub><b>Your library.</b> Continue where you stopped, and browse your shelf by cover.</sub></td>
  </tr>
  <tr>
    <td><img src="docs/screenshots/reader-light.webp" alt="Persuasion open on two facing pages on a paper-coloured background"></td>
    <td><img src="docs/screenshots/reader-dark.webp" alt="Persuasion on two facing pages in light text on a dark coffee background"></td>
  </tr>
  <tr>
    <td colspan="2" align="center"><sub><b>Reading.</b> Two pages side by side when the tablet is held sideways; the controls step out of the way.</sub></td>
  </tr>
  <tr>
    <td><img src="docs/screenshots/settings-light.webp" alt="The reading settings panel beside the page: text size, fonts, margins, page colours, warmth, and page turns or scrolling"></td>
    <td><img src="docs/screenshots/settings-dark.webp" alt="The reading settings panel in the dark theme"></td>
  </tr>
  <tr>
    <td colspan="2" align="center"><sub><b>Make it yours.</b> Text size, fonts, margins, page colour and warmth, changing live beside the page.</sub></td>
  </tr>
  <tr>
    <td><img src="docs/screenshots/detail-light.webp" alt="The details page for Persuasion: cover, author, pages, time left, description and contents"></td>
    <td><img src="docs/screenshots/detail-dark.webp" alt="The details page for Persuasion in the dark theme, showing Continue at 1%"></td>
  </tr>
  <tr>
    <td colspan="2" align="center"><sub><b>Book details.</b> The description, how long is left, and every chapter.</sub></td>
  </tr>
</table>

## What you can do

### Read in comfort

- **Pages that suit the screen.** On a tablet held sideways or a wide window, Monterrey shows
  two pages side by side, like an open book. Hold it upright and you get one.
- **Five page colours:** Paper, Sepia, Dusk, Night, or Auto, which follows your device. A
  **warmth** slider takes the blue out of the page for evening reading.
- **Type you can choose.** Literata, Newsreader, Source Serif 4, Atkinson Hyperlegible Next
  (designed for readers with low vision), or the book's own font. Set the text size, margins,
  and whether pages turn or scroll.
- **Easy page turns.** Tap either side of the page or swipe. Tap the middle to show the
  controls. It works the same way in every kind of book. On the web, the arrow keys, Space and
  Page Up/Down work too.
- **Know how long is left:** minutes left in the chapter, and pages left in a comic or PDF.
- **Respects your settings.** Monterrey follows your device's text size until you choose
  your own, and turns off animations when you've asked for reduced motion.

### Comics and manga

- **Comic book archives (CBZ and CBR) and PDFs**, read as single pages, two-page spreads, or
  one long vertical strip for webtoons.
- **Manga reads right to left**, with page turns and spreads the right way round.
- **Pinch or double-tap to zoom** into a panel.
- **Read online** streams a comic's pages without downloading the whole issue first.
- Long runs are split into one book per issue, labelled with the series, the issue number and
  the cover date.

### Highlights, notes and bookmarks

- Select text to **highlight** it in a choice of colours, or to add a **note**.
- **Bookmark** any page, and add your own notes to a page.
- **Look up a word** in the dictionary (on iPhone and iPad) or in Wiktionary.
- **Search inside the book** for any word or phrase.
- **Export** your notes and quotes from a book as a Markdown file.

### Pick up where you left off, on any device

- Your **reading position, shelves, highlights, notes and collections** stay in step between
  your phone, tablet, computer and browser.
- If another device has read further, Monterrey asks whether to **jump there or stay**.
- **No connection? Keep reading.** Downloaded books open anywhere, and anything you do offline
  is sent to your server when you're back online.

### A library that keeps itself tidy

- **Shelves** for Reading, Want to read and Finished, plus your own **collections**.
- **Search everything:** titles, authors, series, and the full text of your ebooks and PDFs,
  with the matching passages shown.
- **New books appear by themselves.** Drop files into your books folder and they're in your
  library within seconds, with covers.

### Downloads that look after themselves

- A **download queue** with progress, pause and resume. It carries on in the background and
  picks up where it stopped after a restart.
- **Download the next three** books in a series in one tap.
- Set a **storage limit**: when space runs short, the books you've already finished go first,
  oldest first. Books you're still reading are never removed.

### At home and away

- At home, the app **finds your server on your Wi-Fi** by itself.
- Add an **away address** (such as a Tailscale or tunnel address) and the app switches to it
  when you leave home, and back again when you return.

### Share with family and friends

- Give each person their **own account**, with their own shelves, positions and notes.
- Choose **which libraries each person can see**.
- **Sign out a lost phone** from the web, and reset passwords.
- **Upload books from the browser**, protected by automatic daily **backups** of the library
  database and a check that keeps the disk from filling up.

### Works with your other reading apps

Monterrey offers an **OPDS catalog**, the standard way reading apps browse and download from a
library, so apps such as KOReader can use your Monterrey library too.

### The desktop app

[Monterrey Desktop](desktop/README.md) is a small reader for Linux (with macOS and Windows
previews). It reads the EPUB, PDF and comic files on your computer with **no server and no
account**. It can also browse and download **free classics from Project Gutenberg**, point you
to **manga you can read free and legally**, and sync with your Monterrey server when you
connect one.

### Private by design

- Your books and reading history live **on your own hardware**.
- **No Monterrey account, no ads, no tracking.** Search indexes are built on your server.
- Monterrey reads **DRM-free** files. It doesn't remove copy protection.

## What it reads

| | Phone and tablet | Web | Desktop |
|---|:---:|:---:|:---:|
| EPUB ebooks, including fixed-layout (picture books, illustrated editions) | ✅ | ✅ | ✅ |
| PDF | ✅ | ✅ | ✅ |
| Comics: CBZ and CBR | ✅ | ✅ | ✅ |
| Comics: CB7, CBT and folders of images | | | ✅ |

## Get started

1. **Run the server** on a computer that's always on, with Docker. It takes a few minutes; see
   [Running your own server](#running-your-own-server) below, or [deploy.md](deploy.md) for a
   Raspberry Pi or a rented server.
2. **Open your server's address in a web browser** (for example `http://localhost:8080`) and
   create your account. You can start reading straight away.
3. **Add the other apps** if you like:
   - **iPhone, iPad and Android:** there are no store listings yet; build the app from source
     with Flutter (see [app/README.md](app/README.md)). It finds your server on your home
     network, so you only need to sign in.
   - **Desktop:** see [Install and use Monterrey Desktop](desktop/README.md).

---

## Running your own server

The server is published as a Docker image for 64-bit Intel and ARM machines (a NAS, a
Raspberry Pi 4 or 5, a rented server), so you don't need this repository to run it.

1. Save this as `compose.yaml` in a new folder, and change `/path/to/your/books`:

   ```yaml
   services:
     cafe:
       image: ghcr.io/s4njee/cafe:latest
       restart: unless-stopped
       user: "1000:1000" # owns ./data and can read your books
       ports:
         - "8080:8080"
       volumes:
         - /path/to/your/books:/books:ro
         - ./data:/data
   ```

   The same file, with notes, is [docker/compose.yaml](docker/compose.yaml).

2. Start it:

   ```bash
   mkdir -p data && docker compose up -d
   ```

3. Open <http://localhost:8080> and create the admin account.
4. In **Admin → Libraries**, pick the folders that hold your books. Give each a name and a
   kind: **Books**, **Comics**, or **Manga** (whose comics read right to left). Each folder
   becomes a library, scanned straight away, that you can share with some readers or all of
   them. You can rename, rescan and remove libraries there later; removing one keeps
   everyone's reading history in case you add the folder again.

**Admin** also lists any unreadable files, and lets you add readers, reset passwords and
sign out devices.

To build the image from this repository instead, copy `.env.example` to `.env`, set
`BOOKS_DIR`, and run `make up` (it creates `./data`, so it's owned by you, and runs
[compose.yaml](compose.yaml)).

Libraries can also be fixed in settings with `MONTERREY_LIBRARIES` (see `.env.example`).
They show in Admin as set by the environment; only their kind can change there. A
library taken out of `MONTERREY_LIBRARIES` isn't deleted: it stays, with its books, as one
you manage in Admin. Servers set up before libraries could be added in the browser, which
used the default `Library=/books`, keep that library this way.

To enable admin uploads with Compose, set `MONTERREY_UPLOADS_DIR=/data/uploads` in
`.env` and recreate the service with `make up`. In **Admin → Libraries**, drop EPUB
or CBZ files (or PDFs) into **Upload books** or use **Choose files**. The server indexes each
file as it arrives, rejects fingerprints already present in the library, and accepts
up to 512 MiB per file. To turn off uploads while retaining the library and reading
history, add `Uploads=/data/uploads` to `MONTERREY_LIBRARIES` and unset
`MONTERREY_UPLOADS_DIR` in the same configuration change.

Books are picked up automatically. New, changed, moved and deleted files show up within a
few seconds (file watching), and a full rescan runs every `MONTERREY_SCAN_INTERVAL`.
A file that disappears is hidden but kept, with its reading state, for 30 days (or
`MONTERREY_MISSING_GRACE`). That way an unplugged drive doesn't wipe anyone's progress,
and a moved file keeps its identity.

All settings are environment variables (see `.env.example` and `server/internal/config`).
The HTTP API is described in [server/api/openapi.yaml](server/api/openapi.yaml).

| Path in the container | What |
|---|---|
| `/books` | Your books, mounted read-only; libraries are picked from the folders in it (`MONTERREY_LIBRARY_ROOT`) |
| `/data/monterrey.db` | SQLite database (users, books, reading state) |
| `/data/covers`, `/data/cache` | Cover thumbnails and resized comic pages (safe to delete; rebuilt on demand or next scan) |

### Search inside your library

Open **Search library** in the web or mobile app. It searches titles, authors, and series,
as well as the text of EPUBs and PDFs you can access. Each book appears once with up to
three passages. Choose a passage to open its EPUB location or PDF page.

Text is indexed locally with SQLite FTS5 on the server. After an upgrade, the next normal
scan indexes existing EPUBs and PDFs without changing their reading history. **Rescan now**
can start that scan if the server isn't already scanning. Very large books have a bounded
index. Scanned PDFs and image comics without a text layer still match by metadata. No OCR
or external extraction service is used. [SQLite FTS5](https://www.sqlite.org/fts5.html)

### Read with another app using OPDS

Add your server address followed by `/opds` in the reader's OPDS catalog settings.
For older clients or comic page streaming, use `/opds/v1/` explicitly. For clients that
expect OPDS 2.0, use `/opds/v2/`. For example, a local server uses
`http://localhost:8080/opds/v1/`. Use the server's HTTPS address when connecting remotely.

Enter your Monterrey username and password, or open **Account** (or **Admin**) →
**Catalog access (OPDS)** and create a catalog token. Keep the username and paste the
token into the reader's password field instead. The token is shown once and can be
revoked under **Your devices**. Clients that support bearer auth can send it in an
`Authorization: Bearer …` header. Catalog tokens only work on read-only OPDS routes.

Both versions browse allowed libraries, series, personal collections and recently
added books, with search and downloads. Comics also advertise page streaming for
readers that support OPDS-PSE. This does not sync reading progress from those readers.
[OPDS 1.2](https://specs.opds.io/opds-1.2.html) · [OPDS 2.0](https://specs.opds.io/opds-2.0.html) · [OPDS-PSE](https://anansi-project.github.io/docs/opds-pse/specs/v1.0)

## For developers

Monterrey is four programs that share one design:

- **`desktop/`**: Linux reader for DRM-free EPUB, PDF, CBZ and CBR files, with macOS and
  Windows previews. Open a file or add a folder. An unsigned Linux release candidate
  measured 8.1–8.9 MB per installer. [Install and use Monterrey Desktop](desktop/README.md)
- **`app/`**: Flutter app for iOS and Android (phone and tablet), rendering with Readium.
- **`server/`**: Go server that runs in Docker on your machine. It indexes your library,
  syncs progress and highlights, and serves the web reader.
- **`web/`**: web reader for laptops (React + Readium ts-toolkit), bundled into the server image.

Monterrey Desktop can open a password-protected PDF with its password and never saves it.
Encrypted comic archives need an unlocked copy. The app does not remove DRM. Connect a
Monterrey server if you want a shared library or reading-position sync.

The plan, milestones and user stories are in [plan.md](plan.md). The design reference is in
[design/paper-handoff](design/paper-handoff/README.md), and decisions are in [docs/adr](docs/adr/).

### Layout

```
app/       Flutter app (Paper theme in app/lib/theme, generated tokens in tokens.g.dart)
desktop/   Local-first Rust desktop reader, packages and release checks
server/    Go module (cmd/monterrey, internal/…)
web/       Vite + React + TypeScript
design/    tokens.json (source of truth) + the Claude Design handoff
docker/    Dockerfile for the server image
tools/     go wrapper, token generator, font + sample-library fetchers
spikes/    throwaway M0 spike apps
docs/      ADRs and spike notes
```

### Prerequisites

| Tool | Version | Notes |
|---|---|---|
| Flutter | 3.50 (stable) | Dart 3.14 |
| Node | 26 | npm |
| Docker | 29+ | builds and runs the server; also runs Go if it isn't installed |
| Go | 1.27 | optional: `tools/go` runs Go from the `golang:1.27-alpine` image when it isn't on `PATH` |
| Android SDK | API 37 platform | `flutter_readium` needs compileSdk 37 |
| Xcode | for iOS builds | macOS only |

### Common tasks

```bash
make help            # list everything
make tokens          # regenerate Dart/CSS/TS tokens after editing design/tokens.json
make sample-library  # download sample EPUBs + generate EPUB/CBZ/PDF fixtures (tools/sample-library/books)
make test            # Go, web and Flutter tests
make lint            # token check, go vet + staticcheck, tsc + oxlint, flutter analyze
make docker-build    # build the server image (monterrey:dev)
make ci-local        # run every CI job in fresh containers against a clean checkout
make app-run         # run the Flutter app on a device/emulator
```

The Flutter app opens on the server connection screen. Finish server setup in the web UI,
then run `make app-run` and sign in with the same account. Servers on the same network
appear under **On this network** (the server advertises `_monterrey._tcp` over mDNS; see
[deploy.md](deploy.md)). Otherwise enter the server's LAN address
including the port, such as `192.168.1.10:8080`. Android emulators can reach a server on the
development machine at `10.0.2.2:8080`. Use an explicit `https://` URL when your LAN server
uses TLS.

Opening a book downloads it for offline reading. Comics also offer **Read online** for
page streaming. Open **Settings** from the Library avatar to manage downloads and
choose Paper, Night, or system appearance. Sign in with the same account on another device
to share reading positions, shelf status, highlights, notes, and collection membership.
The app uploads offline changes when the server becomes reachable.

The web Library has search, sorting, status shelves, and collections. Open a cover
for book details, then start reading or choose a chapter from **Contents**. EPUB and
CBZ and PDF positions sync with the mobile app. In an EPUB, select text to add a highlight
or note. Comics and PDFs can open as single pages, a two-page spread, or a vertical strip.

In the web reader, use the arrow keys, Space, or Page Up and Page Down to turn pages.
`T` opens Contents when available, `A` opens reading settings, and `F` toggles
fullscreen where supported. Use Control and the scroll wheel or pinch to zoom a comic.

#### Notes

- **Golden tests** (`app/test/goldens`) are pixel snapshots that depend on the host's font
  rasteriser, so CI skips the `golden` tag. Re-record them locally with `make app-goldens`
  after an intended visual change, and review the PNG diff.
- **`/tmp` quota**: on machines where `/tmp` is a small per-user tmpfs, Flutter's test
  compiler fails with "Disk quota exceeded". The Makefile points `TMPDIR` at `~/.cache/monterrey-tmp`.
- **Go build tag**: `readium_nocloud` (default via `tools/go`, the Dockerfile and CI) leaves out
  go-toolkit's S3/GCS support, which cuts the binary from 62 MB to 16 MB.

## Licence

Monterrey's own code is available under the [MIT licence](LICENSE). Included dependencies and
assets keep their own terms; see the
[desktop third-party notices](desktop/packaging/THIRD_PARTY_NOTICES.txt).

Bundled fonts (Literata, DM Sans) are under the SIL Open Font License; see
`app/assets/fonts/*-OFL.txt`. Sample books come from Standard Ebooks (public domain) and are not committed.

The app icon is in [docs/brand](docs/brand/). The screenshots show public-domain books from
[Standard Ebooks](https://standardebooks.org).
