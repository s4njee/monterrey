# Monterrey

A self-hosted reader for EPUB ebooks, CBZ comics and PDFs:

- **`app/`**: Flutter app for iOS and Android (phone and tablet), rendering with Readium.
- **`server/`**: Go server that runs in Docker on your machine. It indexes your library,
  syncs progress and highlights, and serves the web reader.
- **`web/`**: web reader for laptops (React + Readium ts-toolkit), bundled into the server image.

The plan, milestones and user stories are in [plan.md](plan.md). The design reference is in
[design/paper-handoff](design/paper-handoff/README.md), and decisions are in [docs/adr](docs/adr/).

## Layout

```
app/       Flutter app (Paper theme in app/lib/theme, generated tokens in tokens.g.dart)
server/    Go module (cmd/monterrey, internal/…)
web/       Vite + React + TypeScript
design/    tokens.json (source of truth) + the Claude Design handoff
docker/    Dockerfile for the server image
tools/     go wrapper, token generator, font + sample-library fetchers
spikes/    throwaway M0 spike apps
docs/      ADRs and spike notes
```

## Prerequisites

| Tool | Version | Notes |
|---|---|---|
| Flutter | 3.50 (stable) | Dart 3.14 |
| Node | 26 | npm |
| Docker | 29+ | builds and runs the server; also runs Go if it isn't installed |
| Go | 1.27 | optional: `tools/go` runs Go from the `golang:1.27-alpine` image when it isn't on `PATH` |
| Android SDK | API 37 platform | `flutter_readium` needs compileSdk 37 |
| Xcode | for iOS builds | macOS only |

## Common tasks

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

### Notes

- **Golden tests** (`app/test/goldens`) are pixel snapshots that depend on the host's font
  rasteriser, so CI skips the `golden` tag. Re-record them locally with `make app-goldens`
  after an intended visual change, and review the PNG diff.
- **`/tmp` quota**: on machines where `/tmp` is a small per-user tmpfs, Flutter's test
  compiler fails with "Disk quota exceeded". The Makefile points `TMPDIR` at `~/.cache/monterrey-tmp`.
- **Go build tag**: `readium_nocloud` (default via `tools/go`, the Dockerfile and CI) leaves out
  go-toolkit's S3/GCS support, which cuts the binary from 62 MB to 16 MB.

## Running the server

1. Copy the example settings and point `BOOKS_DIR` at your books:

   ```bash
   cp .env.example .env
   ```

2. Start the server. `make up` creates `./data` (so it's owned by you) and runs Docker Compose:

   ```bash
   make up
   ```

3. Open <http://localhost:8080>. On first run you create the admin account; after that
   the page asks readers to sign in. **Admin** lists the libraries and any unreadable files,
   has **Rescan now**, and lets you add readers, reset passwords and sign out devices.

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
| `/books` | Your library, mounted read-only |
| `/data/monterrey.db` | SQLite database (users, books, reading state) |
| `/data/covers`, `/data/cache` | Cover thumbnails and resized comic pages (safe to delete; rebuilt on demand or next scan) |

## Licences

Bundled fonts (Literata, DM Sans) are under the SIL Open Font License; see
`app/assets/fonts/*-OFL.txt`. Sample books come from Standard Ebooks (public domain) and are not committed.
