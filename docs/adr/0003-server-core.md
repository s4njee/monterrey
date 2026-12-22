# ADR 0003: Server core choices (M1)

- **Status:** Accepted (2026-11-23)
- **Related:** plan.md M1; ADR 0002

Small decisions made while building M1. Each is recorded so it isn't relitigated.

| Topic | Decision | Why |
|---|---|---|
| Router | Go standard library `net/http` (method + path patterns), not chi | Go 1.22+ patterns cover everything M1 needs, with no dependency. One route table (`httpapi.routes`) is the API surface, and a test keeps it equal to `api/openapi.yaml`. |
| Database | SQLite via `modernc.org/sqlite` (pure Go), WAL, embedded numbered migrations; a newer schema is refused (no silent downgrade) | One file under `/data`, no CGO, trivial backups. |
| Write transactions | DSN `_txlock=immediate`, `busy_timeout` 10 s | Found by the 5,000-book test: deferred transactions that read then write failed instantly with `SQLITE_BUSY_SNAPSHOT` under parallel scan workers (4,647 of 5,000 files failed). Immediate transactions queue instead. |
| Book identity | Random 80-bit id. Content fingerprint = SHA-256 of size + first and last 64 KiB. | A moved or renamed file is matched to its *missing* old row by fingerprint and keeps its id, progress and highlights. Vanished files are marked missing *before* new ones are saved so the match can happen. |
| Missing files | Hidden immediately, purged after `MONTERREY_MISSING_GRACE` (30 days). An unreadable library root aborts the scan without marking anything missing. | An unmounted drive must not wipe reading state. |
| CBZ | Own reader (`internal/comics`): natural page order, junk filtering, ComicInfo.xml, page sizes and spreads | go-toolkit's image parser panics on junk entries (ADR 0002). |
| EPUB metadata | go-toolkit for parsing; we add plain-text descriptions, sort keys ("Eliot, George"; "Age of Innocence"), positions and words per spine item, and cover fallback to the first image | These drive "N pp.", time-left and the Contents list without reopening files. |
| Contents | TOC entries are mapped onto Readium positions. A single wrapper entry holding most of the book (e.g. "Middlemarch" > Book I…) is unwrapped. | Matches the design's Contents rows ("Book II · Old and Young … 108 pp."). |
| Thumbnails | JPEG q85 at 260 and 480 px wide, not WebP | The standard library has no WebP encoder, and the encoders that exist need CGO or WASM. JPEG keeps the image pure Go. Comic pages are resized on demand in 160 px steps and cached. |
| Auth | argon2id (m=64 MiB, t=2, p=2). 256-bit random tokens, stored as SHA-256. Web: HttpOnly SameSite=Lax cookie plus a required `X-Monterrey-CSRF` header on writes. Devices: bearer tokens. | The custom header can't be sent cross-site without a CORS preflight, which the server never grants. Login is rate-limited per IP+username (5/min) and per IP (30/min). Unknown usernames take the same time as wrong passwords. |
| File watching | fsnotify on every folder, debounced 2 s, then an incremental scan of the library (stat-only for unchanged files: 25 ms for 5,000 books); plus a periodic full scan | Rescanning the whole library on any event is simpler than per-folder scans and still fast. The periodic scan covers network mounts where inotify doesn't fire. |
| Container | distroless static plus Tesseract's own files, non-root, `/data` shipped empty and writable; Compose runs as the host user (`MONTERREY_UID`) | `docker run` works without volumes; with Compose, `./data` stays owned by you. |
