# Monterrey — Ebook & Comic Reader: Project Plan

A self-hosted reading system for EPUB ebooks and CBZ comics:

- **Mobile app** (iOS + Android, phone + tablet): Flutter, with Readium toolkits for EPUB rendering.
- **Server** that runs in Docker on this machine. It indexes a folder of books, serves them to the app, keeps reading progress, highlights and shelves in sync, and serves a **web reader** for laptops and desktops.

Design reference: `design/paper-handoff/` (from the Claude Design project *Warm ebook reader mockups*).
- **1a Paper** (day) and **2a Paper · Night** are the chosen directions.
- The **1b reading-settings sheet** is the reference for the theme/typography picker.
- `README.md` in that folder holds the authoritative tokens, type scale, spacing and per-screen specs. Open `Reader Mockups.dc.html` in a browser to see the mockups.

---

## 1. Scope

### In scope (v1)
- EPUB 2/3 (reflowable; fixed-layout rendered by Readium but not specially tuned) and CBZ.
- One server, a few user accounts (e.g. a household), libraries read from folders on this machine.
- Library, Book Detail and Reading View on mobile and web, in Paper day and night themes.
- Offline reading on mobile (downloaded books), with progress, highlights, notes and shelves synced through the server.
- Reading settings: theme, warmth, text size, font, paged/scroll.

### Out of scope for v1 (candidates for later)
- PDF, CBR/CB7 (RAR needs the non-free `unrar`), MOBI/AZW.
- DRM (LCP/Adobe), a store or purchasing, social features.
- Metadata *editing* or writing changes back into book files.
- Text-to-speech / read-aloud (Readium supports it; it can be a later epic).
- Desktop native apps (the web reader covers laptops).

### Success criteria
1. Start reading an EPUB on the phone, close it, open the same book on a laptop browser, and land within the same paragraph.
2. A 300-page CBZ opens in under 2 s on the LAN, and pages turn with no visible loading.
3. The app reads a downloaded book with the server off or unreachable, and syncs when it is reachable again.
4. Side by side on a tablet, the screens match the 1a/2a mockups (tokens, type, spacing).

---

## 2. Architecture

```mermaid
flowchart LR
  subgraph Phone/Tablet [Flutter app]
    UI[Library / Detail / Reader UI] --> RD[Readium navigator<br/>Kotlin + Swift toolkits]
    UI --> CB[CBZ page viewer<br/>Flutter-native]
    UI --> DB[(Local SQLite<br/>drift)]
  end
  subgraph Docker on this machine
    API[Go server<br/>REST + auth + sync] --> SDB[(SQLite)]
    API --> RW[Readium go-toolkit<br/>EPUB parse + RWPM streaming]
    API --> FS[/books volume, read-only/]
    API --> WEB[Static web app<br/>TS + Readium ts-toolkit]
  end
  UI <-- HTTPS / JSON --> API
  Browser[Laptop browser] <-- HTTPS --> WEB
```

### Technology decisions

| Area | Choice | Why |
|---|---|---|
| Mobile | **Flutter** (stable channel), Riverpod, go_router, drift (SQLite), dio | One codebase for iOS and Android, as the user asked. |
| EPUB rendering (mobile) | **Readium Kotlin + Swift toolkits** through **`flutter_readium` 0.10.1**, pinned and kept behind our own `ReaderEngine` interface ([ADR 0001](docs/adr/0001-readium-flutter.md); Android verified, iOS still to verify on a Mac). | Readium is the standard open reading engine: pagination, CSS preferences, fonts, search, positions and portable **Locators**. |
| CBZ rendering (mobile) | **Flutter-native page viewer** (PageView + InteractiveViewer, image cache), not Readium's image navigator. | Full control over zoom, two-page spreads, webtoon scroll and prefetch. Pages can stream from the server without downloading the whole archive. Progress still uses the Locator shape, so sync stays uniform. |
| Server | **Go** single binary, standard-library `net/http` router, SQLite (modernc, CGO-free), **Readium go-toolkit for EPUB only**, built with tag `readium_nocloud` ([ADR 0002](docs/adr/0002-web-reader.md), [ADR 0003](docs/adr/0003-server-core.md)) | Small image and low memory. go-toolkit parses EPUB and serves a **Readium Web Publication Manifest (RWPM)**, which the browser reader needs. |
| Web reader | **TypeScript + Vite + React**, **Readium ts-toolkit** navigator for EPUB, custom CBZ viewer. Built into the server image as static files. Thorium Web (React on ts-toolkit) is a reference or fork candidate. | ts-toolkit uses the same Locator model as the mobile toolkits, so positions are portable. |
| Design tokens | `design/tokens.json` is the source of truth. A script generates Dart (`ThemeExtension`) and CSS custom properties. | One set of tokens for both clients. Values come from the handoff README. |
| Fonts | Literata and DM Sans (OFL), bundled in the app and the web build. Not loaded from Google Fonts at runtime. | Works offline, and the same fonts are injected into Readium as reading fonts. |
| Deployment | Docker Compose. `/books` mounted read-only, `/data` for the database, covers and cache. Runs as UID 1000. | Runs on this machine (Docker 29, Compose 5 available). |
| Remote access | LAN by default. For use away from home, **Tailscale** (`tailscale serve` for HTTPS with a valid certificate) is recommended over port-forwarding. | iOS App Transport Security needs HTTPS outside the local network, and this avoids exposing the server publicly. |

### Core domain model (server)
- `Library` — a named root folder (e.g. *Books*, *Comics*) with a scan state.
- `Book` — id (stable hash of the relative path plus size, with a content fingerprint to survive renames), format (`epub` / `cbz`), title, subtitle, authors, series and index, year, description, language, page count, TOC, cover path, file size, added/updated timestamps.
- `User`, `Device`, `Session/Token`.
- Per user: `Progress` (Locator + `totalProgression` + device + `updatedAt`), `Status` (reading / want / finished), `Collection` and its items, `Highlight` (Locator range, color, note, timestamps, tombstone), `ReadingStats` (sessions, words-per-minute estimate).

### Locator as the universal position

> **Measured in M0 (S0.3.3):** across web (ts-toolkit) and Android (kotlin-toolkit), 10/10 Locators restored to the same chapter and within ±1 position (about 1 page). Sync therefore restores by `href` + `position`, and prompts the user when devices disagree by more than a page.

Every position (EPUB or CBZ, on mobile or web) is stored as a Readium Locator:
`{ href, type, locations: { progression, totalProgression, position, fragments? }, text: { before, highlight, after } }`.
For CBZ, `href` is the page entry and `position` is the page index. Restoring from `href + progression` is portable across toolkits. `text` context lets us re-anchor if the renderers compute pagination differently.

### Repository layout
```
monterrey/
  plan.md
  design/
    paper-handoff/        # README, Reader Mockups.dc.html, support.js (reference only)
    tokens.json           # generated from the handoff README (M0)
  app/                    # Flutter app
  server/                 # Go module
  web/                    # TS/React web reader
  tools/                  # token generator, sample library, scripts
  docker/                 # Dockerfile(s)
  compose.yaml
```

---

## 3. Milestones overview

| # | Milestone | Outcome | Depends on |
|---|---|---|---|
| **M0** | Foundations & spikes | Repo, CI, tokens, fonts and theme in place. The three risky integrations are proven or have a fallback. | — |
| **M1** | Server core in Docker | `docker compose up` indexes the library and serves an authenticated API with covers, files, CBZ pages and EPUB manifests. | M0 |
| **M2** | Mobile reader MVP | The app connects to the server, browses the library in the Paper design, downloads books and reads EPUB and CBZ offline. | M1 |
| **M3** | Sync | Progress, statuses, highlights and notes sync between devices, with offline queueing. | M2 |
| **M4** | Web reader | Library, detail and reading for EPUB and CBZ in a laptop browser, sharing positions with mobile. | M1, M3 |
| **M5** | Reading experience polish | Full settings sheet, night/warmth, notes screen, time estimates, collections, search, phone layouts, accessibility. | M2–M4 |
| **M6** | Hardening & release | Backups, remote access, TestFlight/Play builds, observability, optional OPDS. | M5 |

**MVP cut line:** M0–M3. After M3 the system is usable day to day on phone and tablet. M4 adds the laptop.

Rough size for one developer working part-time: M0 ≈ 2 wk, M1 ≈ 2–3 wk, M2 ≈ 4–5 wk, M3 ≈ 2–3 wk, M4 ≈ 3 wk, M5 ≈ 4 wk, M6 ≈ 2 wk. Re-estimate after the M0 spikes.

Story IDs: `S<milestone>.<epic>.<n>`. Priority: **P0** must ship in the milestone, **P1** should, **P2** could.

---

## M0 — Foundations & spikes

> **Status (2026-11-23): closed.** Everything that runs on Linux is done and verified. By decision of the project owner, the iOS checks and the real-phone fps check move to M2 (see S2.0.1), and GitHub CI waits on an Actions billing fix; `make ci-local` covers it until then.
>
> | Story | Status | Where |
> |---|---|---|
> | S0.1.1 Monorepo scaffold | ✅ | `app/`, `server/`, `web/`, `Makefile`, `README.md` |
> | S0.1.2 CI | ✅ workflow passes `actionlint`; all 6 jobs pass from a clean checkout via `make ci-local`. ⏳ First run on GitHub needs a remote. | `.github/workflows/ci.yml`, `tools/ci-local.sh` |
> | S0.1.3 Sample library | ✅ 9 Standard Ebooks titles + 5 EPUB / 3 CBZ fixtures | `make sample-library` |
> | S0.2.1 Token source of truth | ✅ JSON → Dart / CSS / TS, `--check` in CI | `design/tokens.json`, `tools/gen_tokens.dart` |
> | S0.2.2 Flutter theme | ✅ theme, fonts, widgets, gallery, goldens (day/night × tablet/phone) | `app/lib/theme`, `app/lib/ui` |
> | S0.2.3 Web theme | ✅ | `web/src/styles` |
> | S0.3.1 Readium in Flutter | ✅ Android: all criteria, 60 fps measured on a host-GPU emulator (p95 16 ms). ⏳ **iOS needs a Mac.** ⏳ Re-check fps on a real phone. | [ADR 0001](docs/adr/0001-readium-flutter.md) |
> | S0.3.2 Server → browser | ✅ | [ADR 0002](docs/adr/0002-web-reader.md) |
> | S0.3.3 Locator portability | ✅ web ↔ Android, 10/10 within ±1 position. ⏳ iOS needs a Mac. | `docs/spikes/out/` |
>
> Findings that change later milestones: go-toolkit's CBZ parser panics on junk entries and sorts pages lexically, so CBZ uses our own reader (M1). `goToProgression` doesn't work for EPUB; use Locators. Text selection reaches Dart only through custom selection actions (Highlight / Note), which matches the design.

### E0.1 Repository & tooling

**S0.1.1 — Monorepo scaffold (P0)**
As a developer, I want a single repo with app, server and web projects so that changes across them land together.
- [ ] `git init` with the layout in §2, a root `README.md`, `.editorconfig` and `.gitignore` covering Flutter, Go, Node and `data/`.
- [ ] `app/` is created with `flutter create` (iOS + Android only; bundle id `dev.monterrey.reader` or similar).
- [ ] `server/` is a Go module, and `go run ./cmd/monterrey` serves `GET /healthz` → `200 ok`.
- [ ] `web/` is a Vite + React + TS app, and `npm run dev` serves a placeholder page.
- [ ] A `Makefile` or `justfile` has `dev`, `test`, `lint` and `build` targets for each project.

**S0.1.2 — CI (P1)**
As a developer, I want automated checks on every push so that regressions are caught early.
- [ ] CI runs `flutter analyze` + `flutter test`, `go vet` + `go test ./...` + `staticcheck`, and `tsc --noEmit` + `vitest` + `eslint`.
- [ ] CI builds the Docker image (without pushing).
- [ ] A failing job blocks merge to `main`.

**S0.1.3 — Sample library (P0)**
As a developer, I want a reproducible test library so that scanning, rendering and sync can be tested without personal files.
- [ ] `tools/sample-library/` fetches a set of public-domain EPUBs (e.g. Middlemarch, Moby-Dick, Persuasion from Standard Ebooks or Gutenberg) and a few freely licensed CBZs.
- [ ] It includes edge cases: an EPUB 2 with only NCX, an EPUB 3 with nav, an EPUB without a cover, an RTL book, a CBZ with `ComicInfo.xml`, a CBZ with nested folders and mixed image formats, and a corrupt file.

### E0.2 Design system foundations

**S0.2.1 — Token source of truth (P0)**
As a developer, I want the handoff tokens in machine-readable form so that both clients match the design exactly.
- [ ] `design/tokens.json` contains every token in the handoff README table for `paper` and `paperNight`, plus the type scale, spacing, radii and shadows.
- [ ] `tools/gen-tokens` writes `app/lib/theme/tokens.g.dart` and `web/src/styles/tokens.css`.
- [ ] Changing a value in `tokens.json` and re-running the generator updates both outputs, and CI fails if the generated files are stale.

**S0.2.2 — Flutter theme (P0)**
As a reader, I want the app to look like the Paper design so that it feels warm and bookish.
- [ ] A `PaperTheme` `ThemeExtension` exposes every token, with day and night variants.
- [ ] Literata (400/500/600 + italic 400) and DM Sans (400/500/600) are bundled as assets, and nothing is fetched at runtime.
- [ ] Text styles match the README scale (40 / 36 / 26 / 20 / 19 / 18 / 16 / 15–11, eyebrow tracking .12–.16em).
- [ ] The theme follows the system appearance by default, and switching crossfades over about 300 ms.
- [ ] A widget-gallery screen (debug builds only) shows buttons, tabs, the progress bar, cover placeholders and list rows in both themes.

**S0.2.3 — Web theme (P1)**
As a laptop reader, I want the web reader to share the same look.
- [ ] `tokens.css` defines the variables under `[data-theme="paper"]` and `[data-theme="paper-night"]`, plus a `prefers-color-scheme` default.
- [ ] The fonts are self-hosted with `font-display: swap`.

### E0.3 Technical spikes (time-boxed, 2–3 days each)

**S0.3.1 — Readium in Flutter on iOS and Android (P0)**
As a developer, I want to know that Readium can render EPUBs inside Flutter so that the mobile architecture is safe.
- [ ] A throwaway app opens a local EPUB in a Readium navigator embedded in a Flutter screen, on a real iPhone/iPad and a real Android device.
- [ ] Shown working: next/previous page, jumping to a TOC entry, receiving `currentLocator` updates in Dart, restoring a saved Locator, applying preferences (theme colors, font size, a custom bundled font, scroll vs. paged), and text selection reported to Dart.
- [ ] A Flutter overlay (top bar and footer) renders above the PlatformView without jank. Page turns hold 60 fps on a mid-range Android device.
- [ ] **Decision recorded** in `docs/adr/0001-readium-flutter.md`: use `flutter_readium` as is, fork it, or write our own plugin. The ADR lists the gaps found.

**S0.3.2 — Server-side EPUB streaming + browser rendering (P0)**
As a developer, I want to confirm that the Go server and ts-toolkit work together so that the web reader is feasible.
- [ ] go-toolkit opens a sample EPUB and serves its RWPM manifest and resources over HTTP.
- [ ] A minimal ts-toolkit page renders that manifest, paginates, and emits Locators.
- [ ] **Decision recorded** in `docs/adr/0002-web-reader.md`: build on ts-toolkit directly, or adapt Thorium Web.

**S0.3.3 — Locator portability (P0)**
As a reader, I want my position to be the same on phone and laptop, so this must be proven early.
- [ ] Locators captured on Android, iOS and web for the same 5 positions in Middlemarch each restore to within the same paragraph on the other two platforms.
- [ ] Any normalisation needed (e.g. href prefixes, `progression` vs. `position`) is documented, along with the fallback: re-anchor using `text.highlight`.

---

## M1 — Server core in Docker

> **Status (2026-11-23): done.** All P0/P1 stories are implemented, tested and verified end to end in Docker against the sample library ([ADR 0003](docs/adr/0003-server-core.md)).
>
> | Area | Evidence |
> |---|---|
> | E1.1 Deployment | `compose.yaml` + `.env.example` + `make up`; image ~10 MB, healthy in seconds; config errors name the variable; first-run setup page, then `409` |
> | E1.2 Ingestion | 13 EPUBs + 3 CBZs scanned, corrupt file reported; moves keep identity; unmounted root marks nothing missing; new file picked up by the watcher in **2.1 s**; 5,000 books: first scan 8.6 s, unchanged rescan **25 ms** |
> | E1.3 Auth | argon2id, device tokens and web sessions, CSRF header, 5/min login limit, users/devices/admin API and pages |
> | E1.4 API | list/search/sort/paginate in **~7 ms** at 5,000 books; detail with Contents mapped to positions; ranged downloads (`206`); EPUB as RWPM; comic pages resized in **73 ms**; `server/api/openapi.yaml` validated with Redocly and checked against the routes |
>
> Changes from the stories as written: thumbnails are JPEG, not WebP (no pure-Go WebP encoder). Book state (`PUT /api/books/{id}/state`) and the home endpoint arrived early, because the library listing needs them. Progress sync itself is still M3.

### E1.1 Deployment & configuration

**S1.1.1 — Docker image & Compose (P0)**
As the server admin, I want to start everything with one command so that it runs reliably on this machine.
- [ ] A multi-stage `docker/Dockerfile` builds the web assets and the Go binary into a minimal runtime image (target < 60 MB). It runs as non-root UID 1000.
- [ ] `compose.yaml` defines the `monterrey` service with `restart: unless-stopped`, port `8080` by default (configurable), a read-only books volume (`${BOOKS_DIR}:/books:ro`), `./data:/data`, and a healthcheck on `/healthz`.
- [ ] `docker compose up -d` on a clean checkout with `.env` set reaches healthy within 30 s.
- [ ] Container restarts and image upgrades keep all data in `/data`.

**S1.1.2 — Configuration (P0)**
As the server admin, I want to configure the server through environment variables or a file.
- [ ] Settings: library roots (name → path), listen address, public base URL, log level, scan interval, thumbnail cache size, and whether to allow self-registration (default off).
- [ ] Invalid configuration fails at startup with a clear message naming the bad key.

**S1.1.3 — First-run setup (P0)**
As the server admin, I want to create the first admin account on first launch so that the server is never left open.
- [ ] While no users exist, the web UI shows only a setup page that creates an admin (username + password ≥ 10 chars).
- [ ] Once an admin exists, the setup endpoint returns `409`.

### E1.2 Library ingestion

**S1.2.1 — Scan library folders (P0)**
As the server admin, I want the server to find every EPUB and CBZ under my library folders.
- [ ] A recursive scan picks up `*.epub` and `*.cbz` (case-insensitive) and skips hidden files and folders.
- [ ] A scan of 5,000 files with no changes finishes in under 30 s. Unchanged files (same mtime and size) are not re-parsed.
- [ ] Corrupt or unreadable files are recorded with an error reason, shown in the admin view, and do not stop the scan.
- [ ] Removed files are marked missing, not deleted, so a temporarily unmounted drive does not wipe progress. They are purged after a configurable grace period.

**S1.2.2 — Watch for changes (P1)**
As the server admin, I want new books to appear without a manual rescan.
- [ ] Filesystem events (fsnotify) trigger an incremental scan of the affected folder within 10 s.
- [ ] A periodic full scan (default every 6 h) covers events missed on network mounts.
- [ ] An admin "Rescan now" action exists in the API and the web UI.

**S1.2.3 — EPUB metadata & TOC (P0)**
As a reader, I want accurate titles, authors and descriptions so that my library looks right.
- [ ] Metadata extracted from the OPF: title, subtitle (EPUB 3 `title-type`), authors with sort names, series (`belongs-to-collection` / calibre meta), language, publication year, description (sanitised HTML → plain text plus limited markup), identifiers.
- [ ] The TOC is extracted from nav or NCX, nested, with hrefs.
- [ ] A page count is computed from the Readium positions list (1 position ≈ 1,024 chars) and stored. If the EPUB has a print `page-list`, it is stored too.
- [ ] A word count is computed for time-left estimates.

**S1.2.4 — CBZ metadata (P0)**
As a comics reader, I want my comics' series and issue info.
- [ ] `ComicInfo.xml` is parsed when present (Series, Number, Title, Writer, Year, Summary, Manga/RTL flag, page types).
- [ ] Otherwise, metadata falls back to the filename and folder (`Series/Series 012.cbz`).
- [ ] Image entries (jpg/jpeg/png/webp/gif/avif) are sorted with natural ordering (`2.jpg` before `10.jpg`), skipping non-images and `__MACOSX`.
- [ ] Page count and per-page dimensions are stored, so spreads (width > height) can be detected.

**S1.2.5 — Covers & thumbnails (P0)**
As a reader, I want real cover art on my shelf.
- [ ] EPUB cover comes from the manifest cover, then the first image in the first spine item. CBZ cover is the `FrontCover` page type, otherwise the first image.
- [ ] Thumbnails are generated at sizes for the grid (≈ 2:3, @2x/@3x) and the detail hero, as WebP, cached in `/data/covers`, served with `ETag` and long cache headers.
- [ ] Books with no cover get a typographic placeholder colour and title, rendered by the client in the mockup style.

### E1.3 Accounts & authentication

**S1.3.1 — Login & tokens (P0)**
As a reader, I want to sign in once per device and stay signed in.
- [ ] Passwords are hashed with argon2id.
- [ ] `POST /api/auth/login` returns a long-lived, revocable **device token** for mobile (name and platform recorded), or sets an `HttpOnly; Secure; SameSite=Lax` session cookie for web.
- [ ] Login is rate-limited (e.g. 5 failures per minute per IP and username).
- [ ] Every API route except `/healthz`, setup and login requires auth.

**S1.3.2 — User & device management (P1)**
As the server admin, I want to add household members and revoke lost devices.
- [ ] The admin can create, disable and delete users and reset passwords.
- [ ] A user can list their devices and sessions and revoke any of them. A revoked token gets `401` on its next call.
- [ ] Optional per-user library access (which libraries each user can see).

### E1.4 Library API

**S1.4.1 — Browse & query (P0)**
As a client, I want to list books with the filters the Library screen needs.
- [ ] `GET /api/books` supports `status=reading|want|finished`, `collection`, `library`, `q`, `sort=recent|title|author|progress`, and cursor pagination.
- [ ] Each item includes id, title, author, format, cover URLs, page count, and the user's progress, status and `lastOpenedAt`.
- [ ] `GET /api/home` returns the "continue reading" book (most recently opened and not finished) plus the shelf, in one call.
- [ ] Responses for 5,000 books return in under 150 ms on this machine.

**S1.4.2 — Book detail (P0)**
- [ ] `GET /api/books/{id}` returns full metadata, TOC with per-chapter page spans, stats (pages, highlights count, time left), and the user's progress Locator.
- [ ] The response contains enough data for the Contents rows ("Read", "Ch. 11 · now", "58 pp.").

**S1.4.3 — File delivery (P0)**
As the mobile app, I want to download the original file for offline reading.
- [ ] `GET /api/books/{id}/file` streams the file with `Content-Length`, `ETag` and **HTTP Range** support, so interrupted downloads resume.

**S1.4.4 — EPUB streaming manifest (P0, needed by M4)**
- [ ] `GET /api/books/{id}/manifest.json` returns an RWPM, and resources are served under `/api/books/{id}/res/...` via go-toolkit, with correct MIME types and auth.

**S1.4.5 — CBZ page streaming (P0)**
As a client, I want individual comic pages without downloading the archive.
- [ ] `GET /api/books/{id}/pages/{n}?w=` returns page *n*, optionally resized to width *w* (preserving aspect, WebP), cached on disk.
- [ ] `GET /api/books/{id}/pages` returns the page list with dimensions and spread flags.
- [ ] The first page responds in under 300 ms (cold) on the LAN for a 50 MB CBZ.

**S1.4.6 — API contract (P1)**
- [ ] An OpenAPI 3 spec lives in `server/api/openapi.yaml` and is checked in CI against handler tests.
- [ ] The Dart and TS API clients are generated from it (or hand-written and covered by contract tests).

---

## M2 — Mobile reader MVP

> **Status (2026-11-23).** The mobile MVP is implemented and runs on the Android tablet
> emulator against M1. The app connects and signs in, shows the Paper library and Book
> Detail, downloads books, and reads local EPUB and CBZ files. The CBZ reader also
> streams pages online. Downloads, Locators, collections and preferences are scoped to
> the server account on this device.
>
> Android smoke checks covered sign-in, Paper and Night reading, jumping into Middlemarch
> from Book Detail, and RTL manga page turns. After shutting down the server and
> restarting the app, the downloaded shelf reopened Middlemarch at page 6 and the manga
> at page 2. An interrupted background download resumed with HTTP 206 on Android.
> Revoking the Android device token prompted sign-in and kept all four downloads.
> Removing a book in Settings updated the download list and storage total.
> The Android worker restarts short partial transfers up to 1 MiB. Android APK builds,
> `make test`, and `make lint` pass.
>
> S2.0.1 still needs a Mac, an iOS device, and a physical mid-range Android phone.
> The 2,000-book mobile frame-rate target also needs measurement. Android's network
> security XML supports domain rules, so the app enforces the private-address policy
> when it accepts a cleartext server origin. Reading positions and collection
> membership were local in M2. M3 adds sync and annotation authoring.
>
> See [mobile setup and usage](app/README.md).

### E2.0 Carried over from M0

**S2.0.1 — iOS and real-device validation (P0)**
As a developer, I want the Readium spike checked on iOS and on a real Android phone before the reader is built on it.
- [ ] `spikes/readium_spike` runs on an iPad simulator and an iPhone/iPad: open, paginate, TOC jump, preferences, selection actions (S0.3.1 criteria).
- [ ] The web and Android Locators in `docs/spikes/out/` restore on iOS within ±1 position, and the other way round (S0.3.3).
- [ ] Page turns on a real mid-range Android phone: p95 frame time ≤ 16.7 ms in a release build.
- [ ] ADR 0001 is updated with the results.

### E2.1 Server connection & sign-in

**S2.1.1 — Connect to a server (P0)**
As a reader, I want to point the app at my home server.
- [ ] The first launch shows a connect screen in Paper styling. The server URL is entered manually (scheme optional; `http://` is accepted only for private-range IPs, `.local` and Tailscale `100.x` addresses).
- [ ] The app checks `/healthz` and the server version, and shows a clear error for unreachable, wrong-service or incompatible-version servers.
- [x] **P2:** discover servers on the LAN via mDNS (`_monterrey._tcp`), which the server advertises. *(Done 2026-12-01: `server/internal/discovery` with host networking in Compose; the connect screen lists servers via `bonsoir`. Verified from macOS Bonjour and on the iPad Air; see deploy.md.)*
- [ ] iOS: `NSAllowsLocalNetworking` and a local-network usage description are set. Android: a network-security config allows cleartext only for private ranges.

**S2.1.2 — Sign in & stay signed in (P0)**
- [ ] Username/password sign-in stores the device token in the Keychain / Android Keystore (`flutter_secure_storage`).
- [ ] A `401` returns the user to sign-in without losing downloaded books or unsynced local changes.
- [ ] Sign out removes the token, and offers to keep or delete downloads.

### E2.2 Library screen (mockup 1a/2a, screen 1)

**S2.2.1 — Library header & tabs (P0)**
As a reader, I want to see my library organised by reading status.
- [ ] Header: "Library" title, search button and avatar circle, with sizes and spacing per the README.
- [ ] Tabs "Reading · Want to read · Finished · Collections" with a 2 px accent underline on the active tab. Switching tabs filters the shelf, and the chosen tab persists.

**S2.2.2 — Continue-reading card (P0)**
- [ ] The card shows the most recently opened unfinished book: cover with spine inset and shadow, "CONTINUE READING" eyebrow, title, "Book II · Chapter 11 · 23 min left in chapter" meta, and a progress bar with the percentage.
- [ ] Tapping the card opens the Reading View at the last position (product decision: in-progress books go straight to reading). Long-press opens Book Detail.
- [ ] The card is hidden when nothing is in progress.
- [ ] Night theme adds the amber ambient glow around the cover.

**S2.2.3 — Shelf grid (P0)**
- [ ] "On your shelf" header with a "Recent ▾" sort menu (Recent, Title, Author, Progress).
- [ ] Tablet portrait: a 4-column grid with 2:3 covers, radius 3/6/6/3, spine inset, shadow, and a 3 px progress line under in-progress books.
- [ ] The grid is lazy-loaded and paginated, and scrolls at 60 fps with 2,000+ books. Covers are cached on disk.
- [ ] Books without art use typographic placeholder covers (title in Literata, author in small caps DM Sans), with colours derived deterministically from the title.
- [ ] Pull to refresh. Empty states for each tab.

**S2.2.4 — Downloaded / offline indicators (P1)**
- [ ] Downloaded books show a subtle badge. When offline, the shelf shows only downloaded books, with a banner saying so.

### E2.3 Book Detail (mockup screen 2)

**S2.3.1 — Detail hero (P0)**
As a reader, I want to see what a book is and resume it.
- [ ] Nav row "‹ Library" and "•••". Hero cover 190×284. Title, italic subtitle, "Author · Year", and stats "880 pages · 14h 20m left · 12 highlights".
- [ ] Primary pill "Continue · 34%" (or "Start reading" if new, "Read again" if finished). Secondary "Notes" pill.
- [ ] The "•••" menu has Mark as want to read / reading / finished, Add to collection, Download / Remove download, and Book info (file name, size, format, library).

**S2.3.2 — Description & contents (P0)**
- [ ] The description is shown in Literata 16/1.6 and clamped with "More" if it is longer than about 8 lines.
- [ ] Contents lists top-level TOC entries, with nested entries expandable. The right column shows "Read" / "Ch. N · now" / "NN pp.".
- [ ] Tapping a row opens the Reading View at that chapter. If the book is not downloaded yet, it is downloaded first.

### E2.4 Downloads & offline storage

**S2.4.1 — Download a book (P0)**
As a reader, I want books stored on my device so that I can read without a connection.
- [ ] Opening a book that is not downloaded starts the download with an inline progress indicator. Downloads resume after interruption (Range requests).
- [ ] Files go to app-private storage, and metadata, TOC and cover are cached in the local DB.
- [ ] Downloads continue while the app is in the background (iOS background URLSession / Android WorkManager via a plugin).

**S2.4.2 — Manage storage (P1)**
- [ ] Settings shows total space used and per-book sizes, and offers to remove downloads.
- [ ] Optional: automatically remove downloads of finished books after N days.

**S2.4.3 — CBZ streaming mode (P1)**
- [ ] CBZs can be read online without a full download by streaming pages (S1.4.5), with the next 3–5 pages prefetched.

### E2.5 EPUB Reading View (mockup screen 3)

**S2.5.1 — Render & paginate (P0)**
As a reader, I want comfortable, book-like pages.
- [ ] The Readium navigator renders the EPUB with Paper tokens injected as Readium preferences: background `bg`, text `ink`, Literata 19 px / 1.65, justified, hyphenation on, and margins matching the 76 px text gutter on tablet.
- [ ] Chapter openings show the eyebrow ("CHAPTER XI") and drop cap where the publisher's CSS allows. This is done via injected user CSS and is best-effort, not forced on books that style their own openings.
- [ ] Tapping the right or left third, or swiping, turns the page with a ~250 ms slide.
- [ ] RTL books turn in the correct direction.

**S2.5.2 — Reader chrome (P0)**
- [ ] Top bar: "‹" back, the book title in Literata italic, and "Aa". Footer: scrubber (3 px track, 11 px accent thumb), "Page X of Y" and "N min left in chapter".
- [ ] A center tap toggles the chrome with a 200 ms fade. The chrome auto-hides on page turn. The status bar hides with the chrome.
- [ ] Dragging the scrubber shows a tooltip with the page and chapter title, and seeks on release.

**S2.5.3 — Save & restore position (P0)**
- [ ] The current Locator is saved locally on every page change (debounced) and when the app goes to the background.
- [ ] Reopening a book restores the exact position. Killing the app mid-chapter loses no more than one page.

**S2.5.4 — Table of contents in reader (P0)**
- [ ] A TOC sheet is reachable from the top bar or a swipe, with the current chapter highlighted. Tapping an entry jumps there.

**S2.5.5 — Basic reading settings (P0; completed in E5.1)**
- [ ] "Aa" opens a bottom sheet with the Paper/Night theme and text size (5 steps). Changes apply live and persist per user, not per book.

### E2.6 CBZ Reading View

**S2.6.1 — Page viewer (P0)**
As a comics reader, I want smooth page turning and zoom.
- [ ] Full-bleed page display on the theme background. Tapping left/right or swiping turns the page. Pinch and double-tap zoom, with panning while zoomed. The next/previous 2 pages are prefetched and decoded.
- [ ] Respects the manga/RTL flag from ComicInfo, with a manual override.
- [ ] The same chrome pattern as EPUB: top bar with title, footer scrubber with page thumbnails while dragging, "Page X of Y".

**S2.6.2 — Layout modes (P1)**
- [ ] Single page, two-page spread in landscape (landscape-native pages always shown alone), and a continuous vertical "webtoon" scroll mode. The mode is remembered per book.

**S2.6.3 — Position (P0)**
- [ ] Progress is stored as a Locator (`href` = page entry, `position` = page index, `totalProgression`) and restored on open.

### E2.7 App basics

**S2.7.1 — Settings screen (P1)**
- [ ] Shows the server and account, theme (System / Paper / Night), downloads and storage, an about page, and open-source licences.

**S2.7.2 — Error handling (P0)**
- [ ] Network errors show inline, retryable messages in the Paper style, never raw exceptions. A book that fails to open shows the reason and a "Report" option that copies diagnostic details.

---

## M3 — Sync

> **Status (2026-11-23).** Implemented and verified on the Android tablet emulator and
> Chromium. The server syncs reading positions, shelf status, highlights, notes, and
> collection membership. Mobile persists changes in an account-scoped outbox and
> reports the last sync and pending count in Settings.
>
> An Android note made offline survived a restart, uploaded on reconnect, and
> rendered on the same passage in Chromium. A browser highlight rendered on the
> selected passage on Android. Chromium restored all five Android Locators from the
> S0.3.3 set within one position. The Android release build tested both **Jump** and
> **Stay** against a newer browser position. Marking a comic finished on its last
> page synced both the status and its final position.
>
> The authenticated browser EPUB view reuses the existing Readium navigator for M3.
> Full web reading and collection management remain in M4 and M5. Native device
> verification remains in S2.0.1. See [ADR 0004](docs/adr/0004-reading-sync.md) for
> conflict resolution, retries, and the M2 migration.

### E3.1 Reading progress sync

**S3.1.1 — Push & pull progress (P0)**
As a reader, I want to continue on another device where I left off.
- [ ] The client sends `PUT /api/books/{id}/progress` with the Locator, `totalProgression`, device id and a client timestamp. The server stores it with its own `receivedAt`.
- [ ] When a book opens, the app fetches the server progress. If it is newer than local and more than one page away, the app shows a non-blocking prompt: "Continue from page 301 (from *Laptop*, 2 h ago)?" with Jump and Stay options.
- [ ] Progress syncs at most every 10 s while reading, and always on pause, close or background.
- [ ] The conflict rule (most recent `updatedAt` wins, with the prompt above when they diverge) is documented and covered by tests.

**S3.1.2 — Library reflects other devices (P0)**
- [ ] The continue-reading card and progress bars use the merged progress. Pulling to refresh or returning to the foreground fetches changes since the last sync token (`GET /api/sync?since=`).

### E3.2 Status & shelves

**S3.2.1 — Reading status (P0)**
As a reader, I want books organised into Reading / Want to read / Finished.
- [ ] Opening a book sets it to Reading automatically, and reaching the last page offers "Mark as finished".
- [ ] Manual status changes from the detail menu sync to all devices.

### E3.3 Highlights & notes

**S3.3.1 — Create highlights (P0)**
As a reader, I want to highlight passages and add notes.
- [ ] Long-pressing text in the EPUB reader shows a selection menu: **Highlight / Note / Copy**.
- [ ] Highlights render with the `highlight` token (background plus 2 px box-shadow padding, radius 2), and up to 4 colours are available (P2).
- [ ] Notes are attached to a highlight. Tapping a highlight opens edit, change colour or delete.
- [ ] Highlights are stored as Locators with `text.before/highlight/after`.

**S3.3.2 — Sync highlights (P0)**
- [ ] Create, update and delete sync with per-item `updatedAt` (last write wins) and tombstones for deletes.
- [ ] A highlight made on mobile appears on web at the same text, and the other way round (checked by the S0.3.3 test set).

### E3.4 Offline-first behaviour

**S3.4.1 — Outbox queue (P0)**
As a reader, I want changes made offline to sync later.
- [ ] All mutations (progress, status, highlights, collections) go into a local outbox and are retried with backoff.
- [ ] The queue survives app restarts. Sync conflicts resolve as defined above without user data loss.
- [ ] A subtle sync indicator in settings shows the last sync time and pending changes.

---

## M4 — Web reader

> **Status (2026-11-29).** The web shell, Library, Book Detail, EPUB and CBZ
> readers, and opt-in admin Uploads library are implemented.
> [The browser smoke test](web/e2e/m4-smoke.mjs) passed in Chrome, Firefox and
> Playwright WebKit, including EPUB and CBZ uploads and duplicate rejection.
> WebKit also passed the touch flow with iPad device emulation. Chrome restored
> all five Android EPUB sample Locators within one position. Native desktop
> and iPadOS Safari verification remains open.

### E4.1 Web shell & auth

**S4.1.1 — Sign in on the web (P0)**
As a laptop reader, I want to sign in from a browser.
- [x] The server serves the SPA at `/`. The sign-in page is styled in Paper.
- [x] Session cookie auth with CSRF protection on mutating requests. Sign out ends the session.

### E4.2 Library & detail on the web

**S4.2.1 — Responsive library (P0)**
- [x] The Library matches the mockup structure (header, tabs, continue card, shelf grid). The grid adapts its column count to the window width (4 → 8+).
- [x] The Book Detail page matches the mockup, with Contents rows linking into the reader.
- [x] Day/night follows the OS, with a manual toggle.

**S4.2.2 — Upload books (P2)**
- [x] An admin can drag and drop EPUB/CBZ files into a configured writable "Uploads" library. They appear after the scan. Duplicates are detected by fingerprint.

### E4.3 EPUB in the browser

**S4.3.1 — Read EPUB (P0)**
As a laptop reader, I want to read in the browser with the same feel as the app.
- [x] The ts-toolkit navigator loads the book's RWPM (S1.4.4) and applies the Paper reading preferences (same fonts, size steps, themes).
- [x] Paginated by default, with two pages side by side in landscape windows ≥ 1150 px wide (Auto, backlog R3.1, B3.10; 900 px for comics and fixed-layout books); one or two pages can also be fixed.
- [x] Shared chrome: back, title, "Aa", TOC, scrubber, and "Page X of Y".

**S4.3.2 — Sync on the web (P0)**
- [x] Opening a book restores the synced position. Progress and highlights sync using the same API and rules as mobile.
- [x] Highlights and notes can be created with mouse selection.

### E4.4 CBZ in the browser

**S4.4.1 — Read CBZ (P0)**
- [x] Pages are streamed at an appropriate width for the window and devicePixelRatio, with prefetching.
- [x] Single-page, two-page spread and vertical scroll modes. Zoom with ctrl+scroll or pinch.

### E4.5 Desktop ergonomics

**S4.5.1 — Keyboard & mouse (P1)**
- [x] ←/→, Space and PageUp/PageDown turn pages. `T` opens the TOC, `A` opens settings, `F` toggles fullscreen, `Esc` closes overlays.
- [x] Clicking the page margins turns the page. The scroll wheel turns pages in paged mode.

**S4.5.2 — Browser support (P1)**
- [x] Chrome and Firefox desktop reader smoke tests.
- [x] Playwright WebKit desktop smoke test and iPad emulated touch flow.
- [ ] Verify native Safari on macOS and iPadOS.

---

## M5 — Reading experience polish

> **Status (2026-11-23).** The reading-polish pass is implemented on mobile and web.
> It was verified on the Android tablet emulator (and at phone size with 200% font scale)
> and in Chrome via [web/e2e/m5-settings.mjs](web/e2e/m5-settings.mjs). The M4 smoke test
> was updated for the new settings panel and still passes. Settings and reading speed are
> per-user server state (`GET/PUT /api/me/settings`, `POST /api/me/reading-speed`).
> In-book search is `GET /api/books/{id}/search` on web and Readium search on mobile; both
> found the same 659 matches in Middlemarch.
>
> | Story | Status | Notes |
> |---|---|---|
> | S5.1.1 settings sheet | Done (P0/P1) | Swatches Auto/Paper/Sepia/Dusk/Night, warmth 2200–6500 K, 7 sizes, 5 fonts, Page turns/Scroll. Changes preview live behind a clear sheet and sync last-write-wins across devices (web ↔ Android checked). Per-book overrides (P2) are open. |
> | S5.1.2 advanced typography | Done | Line height, margins, justify, hyphenation and publisher styles. ts-toolkit has no publisher-styles switch, so that toggle only takes effect on mobile. |
> | S5.2.1 day/night everywhere | Partial | The reader, sheets and dialogs follow the page theme. Goldens still only cover the widget gallery, not every screen. Pressed states were not audited. |
> | S5.3.1 notes list | Done, design pending | Grouped by chapter, with colour filter, search and jump to passage on both clients. Its frame is option 3a in `design/paper-handoff` (B7.10). |
> | S5.3.2 export | Done | Markdown via the share sheet on mobile and a download on web. |
> | S5.4.1 time left | Done | Median of the last 200 page-dwell samples (3 s–5 min, 60–1200 wpm), 250 wpm until 10 samples. CBZ shows pages left. |
> | S5.4.2 stats (P2) | Open | |
> | S5.5.1 collections | Not audited | Collections exist from M3. Rename/delete, cover mosaics and series auto-collections have not been checked against this story. |
> | S5.6.1 library search | Existing | Shipped in M2/M4. Not re-verified in M5. |
> | S5.6.2 in-book search | Done | Snippets with chapter titles. Jumping highlights the match (decoration group `monterrey-search`). |
> | S5.7.1 phone layouts | Partial | Below 600 dp: 3-column shelf and 20 px gutters. Library and detail were checked at 1080×2340 and 200% font. The phone frames are option 3b in `design/paper-handoff` (B7.10); the landscape two-column reader is open. |
> | S5.7.2 accessibility | Partial | Reduce Motion (Flutter `disableAnimations`, CSS `prefers-reduced-motion`) is done. High-contrast palettes apply when the OS asks (`highContrast` / `prefers-contrast: more`). TalkBack/VoiceOver walkthroughs and the reader chrome at 200% are open. |
>
> **Contrast exceptions.** With the default tokens, `text-faint` (2.3–2.8:1) and
> `text-tertiary` (2.8–4.0:1) on `bg`, and the day `accent` (4.3:1), fall below AA 4.5:1.
> They are kept for decorative and secondary text, as designed. The `highContrast` section of
> [design/tokens.json](design/tokens.json) raises all three above 4.5:1 and is applied
> automatically when the OS requests more contrast. Whether to change the defaults
> is a designer decision.

### E5.1 Reading settings sheet (reference: 1b, screen 3, restyled with Paper tokens)

**S5.1.1 — Full settings sheet (P0)**
As a reader, I want to tune the page to my taste and lighting.
- [ ] The sheet has a "Reading settings" title and "Done", and contains:
  - Theme swatches: **Paper, Sepia, Dusk, Night**. Paper and Night use the handoff tokens. Sepia and Dusk are new intermediate palettes, to be defined and documented in `tokens.json`.
  - **Warmth** slider (Kelvin label, e.g. 2200 K–6500 K). It applies a warm tint over the reading surface and chrome without changing the token palette.
  - Text-size stepper (A · dots · A), 7 steps.
  - Font picker: Literata (default), plus 3–4 bundled OFL alternatives (e.g. Newsreader, Source Serif, Atkinson Hyperlegible) and "Publisher default".
  - **Page turns / Scroll** segmented toggle.
- [ ] All changes preview live behind the sheet, persist, and sync per user (P1). They apply identically on web.
- [ ] P2: per-book overrides (e.g. a larger font for one book).

**S5.1.2 — Advanced typography (P2)**
- [ ] Line height, margins, justification on/off, hyphenation on/off, and publisher styles on/off, all mapped to Readium preferences.

### E5.2 Theming app-wide

**S5.2.1 — Day/night everywhere (P0)**
- [ ] Every screen (library, detail, reader, sheets, dialogs, connect and sign-in) is correct in both themes. Golden tests cover each screen in both themes on a tablet and a phone size.
- [ ] Pressed states: buttons darken about 8% in day and lighten about 8% at night. List rows get a `surface` background on press.

### E5.3 Notes & highlights screen (not in the mockups — design to follow)

**S5.3.1 — Notes list (P0)**
As a reader, I want to review everything I highlighted in a book.
- [ ] The "Notes" button on Book Detail opens a list of highlights grouped by chapter, showing quote, note, colour and date. Tapping one jumps to it in the reader.
- [ ] The list can be filtered by colour and searched.
- [ ] A design pass is done first: add a frame to the Claude Design project and update `design/`.

**S5.3.2 — Export (P2)**
- [ ] Highlights and notes for a book export as Markdown (share sheet on mobile, download on web).

### E5.4 Reading time & stats

**S5.4.1 — Time-left estimates (P0)**
As a reader, I want to know how long until the end of the chapter and book.
- [ ] "N min left in chapter" and "Xh Ym left" are computed as words remaining ÷ the user's reading speed.
- [ ] The speed starts at 250 wpm and is learned from reading sessions, using a median of page dwell times and ignoring pauses over 5 min. It syncs per user.
- [ ] CBZ shows "N pages left" instead.

**S5.4.2 — Reading stats (P2)**
- [ ] Time read per day/week, books finished per year, and a streak. Shown in a simple stats view.

### E5.5 Collections

**S5.5.1 — Collections (P1)**
As a reader, I want my own groupings (e.g. "Victorian", "Book club").
- [ ] Create, rename and delete collections. Add or remove books from Book Detail or with a multi-select on the shelf.
- [ ] The Collections tab lists collections with cover mosaics, and opening one shows its shelf. Collections sync.
- [ ] Series detected from metadata appear as automatic, read-only collections.

### E5.6 Search

**S5.6.1 — Library search (P0)**
- [ ] The search button opens a search field with as-you-type results for title, author and series (server FTS5, local DB when offline).

**S5.6.2 — In-book search (P1)**
- [ ] Full-text search inside an EPUB (Readium search service on mobile, server-side or ts-toolkit search on web). Results show context snippets and jump to the match with it highlighted.

### E5.7 Phone layouts & accessibility

**S5.7.1 — Phone layouts (P0)**
As a phone reader, I want the app to work well on a small screen. The mockups are tablet-only.
- [ ] Compact breakpoint (< 600 dp): page gutters 20–24, Library title 32, a 3-column shelf grid, the continue card stacked or tightened, the detail hero cover reduced to about 120×180, reading gutters about 24 px with the measure preserved.
- [ ] Landscape tablet: a wider grid, and a two-column reader option.
- [ ] Phone layouts are reviewed against the design. Ideally phone frames are added to the Claude Design project first.

**S5.7.2 — Accessibility (P0)**
- [ ] All controls have semantic labels. VoiceOver and TalkBack can navigate the library, open a book, and read the text (Readium exposes text to screen readers).
- [ ] Text in the chrome respects the system font scale up to 200% without clipping.
- [ ] Colour contrast is checked. Some tokens (`text-faint` on `bg`) may fall below 4.5:1. Either adjust them for non-decorative text or document the exception.
- [ ] Reduce Motion disables slide and crossfade animations.

---

## M6 — Hardening & release

### E6.1 Data safety

**S6.1.1 — Backups (P0)**
As the server admin, I want my progress and highlights to be safe.
- [ ] A nightly SQLite online backup to `/data/backups` keeps the last 14 copies. A `monterrey backup` / `restore` CLI exists.
- [ ] Restore is documented and tested in CI against a fixture database.

**S6.1.2 — Migrations & upgrades (P0)**
- [ ] Database migrations are versioned and run at startup. A downgrade is refused with a clear message.
- [ ] Clients send their version, and the server rejects incompatible clients with an "update the app" message.

### E6.2 Remote access

**S6.2.1 — Away-from-home access (P1)**
As a reader, I want to reach my library when I'm not at home.
- [ ] Documented setup for Tailscale (`tailscale serve` HTTPS on the tailnet), plus an alternative behind Caddy with Let's Encrypt if the admin chooses to expose it publicly.
- [ ] The app can store a LAN URL and a remote URL, and picks whichever is reachable.

### E6.3 Distribution

**S6.3.1 — Android builds (P0)**
- [ ] A signed release APK/AAB is built in CI. Sideloading works, with Play internal testing as an option.

**S6.3.2 — iOS builds (P0)**
- [ ] A TestFlight build via fastlane or Xcode Cloud, with the app icon, launch screen and a privacy manifest. It requires an Apple Developer account.

### E6.4 Interoperability (P2)

**S6.4.1 — OPDS 2.0 catalog**
As a reader, I want to browse my server from other reading apps such as Thorium.
- [x] `/opds/v2/` provides navigation, recently added books, search and acquisition links, with Basic or token authentication. `/opds/v1/` also serves Atom and comic page streams. [Reader setup](README.md#read-with-another-app-using-opds)

### E6.5 Observability

**S6.5.1 — Logs & health (P1)**
- [ ] Structured JSON logs. `/healthz` and `/readyz`. An admin page shows library counts, scan status, failed files, disk use and version.

---

## 4. Cross-cutting definition of done
- Unit tests cover the logic: parsers, sync merge rules, time estimates, token generation.
- Widget/golden tests cover each mockup screen in both themes.
- API endpoints have handler tests, and the OpenAPI spec is updated.
- No personal data or book contents leave this machine. There are no third-party analytics.
- Works offline where the story implies it.
- Visual QA against `design/paper-handoff/Reader Mockups.dc.html` for any story that touches UI.

## 5. Risks & mitigations

| Risk | Impact | Mitigation |
|---|---|---|
| The Flutter ↔ Readium bridge is immature or misses features (selection, decorations, preferences) | High: blocks the mobile reader | Spike S0.3.1 first. Fallback is our own thin federated plugin. Keep Readium behind a `ReaderEngine` Dart interface. |
| PlatformView performance or gesture conflicts with Flutter overlays | Medium | Use Hybrid Composition on Android, and keep the overlay minimal. The spike measures fps. |
| Locator drift between the Kotlin, Swift and TS toolkits | Medium: progress lands on the wrong page | S0.3.3 test set, `text` context re-anchoring, and a "jump" prompt instead of a silent move. |
| go-toolkit gaps in RWPM serving | Medium: affects the web reader | Spike S0.3.2. Fallback: unzip-and-serve plus a hand-built manifest, or a Node sidecar with ts-toolkit's streamer. |
| Phone layouts are undesigned | Medium | S5.7.1, plus asking for phone frames in the design project early. |
| iOS distribution needs a paid developer account | Low/medium | Use Android and the web for daily use until it exists. |
| Large CBZs and memory on low-end phones | Medium | Server-side resizing, decoding at display size, and a bounded image cache. |

## 6. Open questions
1. **Users:** only you, or household accounts too? The plan supports a few users, and dropping that simplifies M1.
2. **Remote access:** is Tailscale acceptable, or do you want a public HTTPS endpoint?
3. **Formats:** are PDF and CBR needed? PDF works through Readium. CBR needs `unrar`, or a conversion to CBZ on ingest.
4. **Library location:** which folder(s) on this machine hold the books? Should the server ever write there (uploads), or stay read-only?
5. **Tapping a book on the shelf:** go straight into reading for in-progress books (assumed), or always go to Book Detail?
6. **Sepia and Dusk themes** from the 1b sheet: should they get designs, or should they be derived from the Paper/Night tokens?
7. **Notes screen and phone frames:** design them in Claude Design before M5, or let implementation propose them?
