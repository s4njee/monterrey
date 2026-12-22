# Monterrey Desktop — plan

A small desktop reader for EPUB, PDF, CBZ and CBR, written in Rust, in the same coffee-and-paper
design as the rest of Monterrey. It opens files from your disk offline with no account. Connect a
Monterrey server if you want a shared library or reading-position sync.

It follows the conventions of the main [plan.md](../plan.md):

- **Priority:** P0 is needed for the first release, P1 should follow soon after, and P2 is nice to have.
- **Size:** S is under a day, M is a few days, and L is a week or more.
- **Status:** December 2026. D0 is done ([ADR 0005](../docs/adr/0005-desktop-toolkit.md)). D1 (local reader),
  D2 (server), D3 (desktop polish) and the Linux packages (SD4.1) are built in `desktop/core`,
  `desktop/app` and `desktop/packaging` (see [README](README.md)), with the open items below.

---

## 1. Goals

1. **Small.** A hard budget of **20 MB** for the binary and every installer bundle on each
   platform (`desktop/tools/size-check.sh`, `make desktop-size`), a quick cold start, and low
   memory at rest. The universal macOS binary is measured one chip's copy at a time. This is the main goal and decided the toolkit. The tested Linux candidate
   was 12.9 MB before packaging, with installers of 8.1–8.9 MB.
2. **Local first.** Opening `book.epub` or `comic.cbr` (by double-click, drag and drop, or
   `monterrey path/to/file`) just works, with no server and no sign-in. A folder can be added as a
   local library.
3. **Same reading experience.** The same sensible defaults, settings sidebar, themes (Paper, Sepia,
   Dusk, near-black coffee Night), fonts and place-keeping as the web and iPad readers. See
   [the reader backlog](../docs/legacy/backlog.md) groups R1–R3.
4. **Server when wanted.** It finds servers on the network (`_monterrey._tcp`), signs in, streams or
   downloads books, and syncs positions, highlights and reading settings with your other devices.
5. **Linux first, then macOS and Windows.** The owner reads on CachyOS (Arch), so Linux comes
   first.

**Not in the first release.** DRM removal and encrypted comic archives are out of scope.
The R2 reader accepts a PDF's password without storing it. CB7, richer library management, metadata
editing and conversion are later work in the [production backlog](../docs/legacy/desktop/backlog-prod.md). The desktop app
does not host a server.

---

## 2. The toolkit: gpui or Tauri

### 2.1 The question underneath: does EPUB need a web engine?

An EPUB is a zip of XHTML, CSS, images, fonts and sometimes SVG, MathML or JavaScript. Rendering one
well means doing most of what a browser does:

- **CSS:** the cascade, selectors, inherited publisher styles, `@font-face`, floats, tables,
  `column` layout for pagination, hyphenation by language, and `writing-mode` for vertical Japanese.
- **Embedded content:** SVG, MathML (textbooks, such as the Computer Graphics book in this library,
  which also ships MathJax), inline images, ruby annotations, right-to-left text and bidi.
- **Interaction:** text selection that maps to a position in the book (highlights, notes, search
  hits), and footnote links.

There are four ways to get that:

| Option | What renders EPUB | Fidelity | Effort | State in Dec 2026 |
|---|---|---|---|---|
| **A. System webview** (WebKitGTK, WKWebView, WebView2) | A real browser engine | Very high: it is how EPUB is meant to be read. Readium's ts-toolkit (used by our web reader) runs on it unchanged. | Low: reuse the web reader. | Stable. Tauri 2 needs WebKitGTK 4.1 on Linux. |
| **B. Own renderer in Rust** (parse XHTML/CSS, lay out with a text engine) | Our code | Low to medium: a CSS subset, no MathML, weak tables and floats. Real-world EPUBs (like the textbooks in this library) break. | Very high: months, and never finished. | — |
| **C. Blitz** (Stylo CSS + Taffy layout + Vello, pure Rust) | An embeddable HTML/CSS engine | Medium and rising: good CSS layout, but no JavaScript, and selection, MathML and paged columns are open. | Medium, plus engine work. | Experimental (alpha releases in 2026). Worth watching, not building on. |
| **D. Servo** | A full Rust browser engine | High | High: heavy to embed and large. | Maintained again, but embedding is not light. |

**Yes, EPUB benefits from a webview.** There's also a concrete reason beyond fidelity: **position
compatibility**. Monterrey syncs your place as Readium Locators (chapter file, progression, text
around the spot). The web reader and the apps get these from Readium navigators running on real
browser engines. A desktop reader on the same ts-toolkit navigator produces the same Locators, so
"continue on the iPad" lands on the same sentence (backlog R3.3, R6.2). A home-grown renderer would
need its own mapping between its layout and Readium's positions, which is a permanent source of
off-by-a-page bugs.

Comics are the opposite: a comic page is an image. Any toolkit can show it well, and a GPU-native
one can do zoom and panning more smoothly than a webview.

### 2.2 Tauri 2

Tauri apps are a Rust core plus a web front-end shown in the **operating system's own webview**: no
bundled browser.

**For:**
- **Smallest binary.** The app binary is typically a few MB, because the webview comes from the
  system. On Linux that holds for `.deb`, `.rpm`, AUR and Flatpak (whose GNOME runtime includes
  WebKitGTK). It does *not* hold for AppImage, which bundles WebKitGTK and grows past 70 MB. AppImage
  is therefore not a target.
- **EPUB as good as the web reader**, with the same ts-toolkit navigator and Locators.
- **Most of the UI already exists.** `web/` has the library, book detail, the EPUB and comic
  readers, the settings sidebar, notes, search and the coffee tokens (about 2,300 lines in
  `web/src/reader` alone). The desktop app adds a platform adapter, not a second UI.
- **Rust where it counts:** local files, archives (including CBR), the local library index, the
  server client, sync, and serving book resources to the webview over a custom protocol (no
  localhost port).
- **Mature:** stable since Tauri 2.0. It has menus, file associations, deep links, an updater,
  signing and bundling for all three platforms.

**Against:**
- **Three engines to test:** WebKitGTK on Linux, WKWebView on macOS and WebView2 (Chromium) on
  Windows. The web reader is already tested on Playwright WebKit, Firefox and Chromium (M4), which
  covers the families, but WebKitGTK versions vary by distro.
- **Memory:** a webview process costs on the order of 100 MB once a book is open. That's fine for a
  reader, but it isn't "tiny".
- **Feel:** it's a web UI in a native window. Menus, file dialogs and the title bar are native, the
  rest is HTML. With the Paper design that's acceptable, but it isn't GPU-native.
- **Comics:** big pages go through the webview's image decoder. The web comic reader is smooth on
  WebKit, but very large CBRs need Rust-side downscaling (as the server already does).

### 2.3 gpui

gpui is the GPU-accelerated UI framework behind the Zed editor: native, fast and pure Rust, with
no web engine of its own. It is published on crates.io (0.2.x) and runs on macOS, Linux and Windows.

**For:**
- **Native and fast:** GPU-drawn UI, very low input latency, small memory at rest, and no JavaScript.
- **Excellent for comics:** pages as GPU textures, smooth zoom and pan, and prefetching are all
  natural.
- **One language:** everything in Rust.
- **Self-contained rendering:** the same pixels on every platform, with no distro webview to depend
  on.

**Against:**
- **EPUB needs a web engine anyway.** Without one, it's option B (low fidelity, huge effort). With
  one, it's gpui *plus* a webview: gpui-component has an optional `WebView` built on wry (Tauri's
  webview library), and there's a separate, explicitly experimental gpui-wry crate (now gpui-webview 0.12, X11 or XWayland only on Linux). You'd then carry
  both UI stacks, and the webview is a native child view: gpui can't draw over it, so popovers and
  sheets have to sit beside the page (the R1.1 sidebar does; a bottom sheet over the page
  wouldn't).
- **Bigger, not smaller:** gpui and its renderer in the binary, plus the same system-webview
  dependency for EPUB. Likely the largest option, to be measured.
- **Everything else is new code:** the library, book detail, settings sidebar, notes, search and
  sign-in would all be rewritten in gpui. That's months of UI work the web reader has already
  done, and two UIs to keep in step afterwards.
- **Young API:** gpui is pre-1.0 and changes between Zed releases, with thin documentation outside
  Zed.

### 2.4 Recommendation: Tauri 2, reusing the web reader

| | Tauri 2 | gpui + webview | gpui, own EPUB renderer |
|---|---|---|---|
| Download size (Linux package) | **Smallest** (system WebKitGTK) | Larger (gpui + system webview) | Medium |
| EPUB fidelity | **Browser-grade** | **Browser-grade** | Low |
| Locators compatible with web/iPad | **Yes** (same ts-toolkit) | Yes | Hard |
| Comics | Good (Rust downscaling) | **Best** | **Best** |
| Work to first release | **Low** (reuse `web/`) | High (new UI + bridge) | Very high |
| Native feel | Good | **Best** | **Best** |
| Maturity | **Stable** | Experimental bridge | Experimental |

**Choose Tauri 2.** The main goal (a small download) and the hardest problem (rendering real EPUBs
faithfully and in sync with the other readers) both point to the system webview. Tauri is the
smallest, most mature way to ship one, and it lets the desktop app reuse almost all of the web
reader.

gpui's real advantages (comics and native feel) don't outweigh rewriting the whole UI and still
needing a webview for EPUB. **Revisit** if Blitz matures into a dependable paged EPUB renderer with
selection: then a pure-Rust reader stops costing EPUB fidelity, and gpui becomes worth another look.

**Confirmed by the D0 spike** ([ADR 0005](../docs/adr/0005-desktop-toolkit.md)), on Linux:

- **Size:** Tauri's binary is 6.8 MB, including the web reader. The gpui binary is 17.5 MB
  without it.
- **EPUB:** both prototypes render with the same WebKitGTK, so fidelity is equal. Tauri was
  slightly faster: 57 ms page turns against 67 ms.
- **Comics:** gpui was better, at about 100 MB at rest against about 280 MB.
- **gpui-webview's costs:** it only runs on X11 or XWayland, needs Rust 1.100 or later, and
  can't share a lockfile with Tauri.

The comic lesson carries over: Tauri should only ever receive screen-sized pages from Rust
(ED1.3).

---

## 3. Architecture (Tauri)

```text
┌──────────────── webview: web/ (embedded), same app as the browser ──────┐
│  Library · Book detail · EpubReader (ts-toolkit) · ComicReader ·         │
│  ReadingSettingsPanel · Notes · Search · Paper/coffee tokens             │
│  platform.ts: Open… / Add folder / drop; no accounts on the desktop      │
└────────┬─────────────────────────────────────────────────────────────────┘
         │ fetch('/api/…') and book resources, over monterrey://localhost
┌────────┴──────────── desktop/app (Tauri shell, ~150 lines) ──────────────┐
│  protocol: embedded web/dist · /api → core · native Open/folder dialogs  │
│  window, drag and drop, command-line files                                │
├──────────────────────── desktop/core (Rust) ──────────────────────────────┤
│  api:     the server's /api shapes (books, home, progress, highlights,    │
│           settings, pages, search, pub/manifest) + /api/local/*           │
│  store:   library.json + state.json; local ids from the file fingerprint  │
│  epub:    OPF/nav/NCX → Readium Web Publication Manifest + positions      │
│  comics:  CBZ (zip), CBR (unrar), ComicInfo, page downscaling (image)     │
│  server:  sign-in, server books (proxied or downloaded), sync queue,      │
│           mDNS discovery (D2); token in the OS keychain via the shell     │
│  later:   CB7 (P1)                                                        │
└───────────────────────────────────────────────────────────────────────────┘
```

- **One front-end, one API.** The desktop shell serves the same `web/` build, and the core answers
  the same `/api/...` requests the Go server does, with the same response shapes. So the library,
  book detail and both readers run unchanged; the only desktop branches are in
  `web/src/platform.ts` and `components/DesktopActions.tsx` (Open…, Add folder, no sign-in).
  A fix to a reader lands in both.
- **Everything over `monterrey://localhost`.** The app, the API and book resources share one
  origin through a custom protocol, not a localhost port, so nothing else on the machine can
  reach the library.
- **Local state in two JSON files** (`library.json`, `state.json` in the app data folder),
  rewritten atomically on change. A library of thousands of books may want SQLite later; the
  store is one module, so that swap stays contained. A local book's id comes from its content
  fingerprint (size + first and last 64 KiB, the same fingerprint the server stores), so a moved
  file keeps its place and highlights. The server's own book ids are random, so a downloaded book
  is linked to its server id and shown and synced under it.
- **The server beside the local library (D2).** Signed in, the core lists the server's books with
  the local ones and passes a server-only book's manifest, resources, comic pages and search on
  to the server (the token never reaches the page). Reading state stays in `state.json`; changes
  to books the server has are queued in `server.json` and sent when it's reachable, and the
  server's change feed (`/api/sync`) is applied back. Every value carries its own clock and the
  newer one wins, as in the apps. Books only on this computer are never sent.
- **EPUB to manifest in Rust.** A small converter (container.xml → OPF → nav/NCX →
  Readium Web Publication Manifest) plus the positions list. Readium's rule (and Adobe RMSDK's) is
  one position per 1,024 bytes of each chapter's **compressed** size inside the zip (the archive
  entry length), not of its text. That detail is easy to get wrong. Its output must match the
  server's go-toolkit output on the whole sample library, so Locators and page numbers are
  identical everywhere.
- **Comics in Rust:** CBZ with `zip`, CBR with `unrar`, and CB7 with `sevenz-rust` (P1). Pages are
  extracted on demand and downscaled to the window size for big pages, mirroring the server.
  ComicInfo.xml gives reading direction and series.
- **Design:** `design/tokens.json` and `design/reading-settings.json` already generate the CSS and
  TypeScript the web reader uses, so the coffee palette (Night `#110C09`) and defaults come along
  for free.
- **Small by construction:** release profile with LTO, `opt-level = "s"`, `panic = "abort"`,
  `strip = true` and `codegen-units = 1`, plus only the Tauri plugins actually used.

---

## 4. Milestones

| Milestone | Outcome | Depends on |
|---|---|---|
| **D0** Spike and decision | Both toolkits measured. Decision recorded in an ADR. | — |
| **D1** Local reader | Opens EPUB, CBZ and CBR files and folders from disk, with the full reading experience, offline. | D0 |
| **D2** Server | Discovers and signs in to a Monterrey server, reads and downloads its books, syncs with other devices. | D1, server R5.4 (CBR) for server comics |
| **D3** Desktop polish | Menus, shortcuts, multiple windows, accessibility, performance budgets met. | D1 |
| **D4** Packaging and release | Signed packages for Linux, then Windows and macOS, with updates. | D1–D3 |

---

## D0 — Spike and decision

**SD0.1 — Two thin prototypes (P0, M)**
As the developer, I want to measure both toolkits before committing.
- [x] **Tauri prototype** (`desktop/spike/tauri`):
  - opens a local EPUB through `monterrey://` with the existing web reader;
  - opens a CBZ or CBR in a minimal comic viewer.
- [x] **gpui prototype** (`desktop/spike/gpui`):
  - a native comic page view, without zoom or pan;
  - the same EPUB in `gpui-webview`.
  - It doesn't have a gpui sidebar.
- [x] Both are built with the release profile above. They share `desktop/spike/core`, whose
  manifests match the server on all 19 EPUBs.

**SD0.2 — Measurements (P0, S)**
- [x] Linux (CachyOS, Wayland; gpui through XWayland): binary size, first page, memory and page
  turns. Recorded in ADR 0005.
- [ ] For each prototype on Linux X11, and on macOS and Windows where available, record:
  - binary and package size;
  - cold start to the first page of Middlemarch;
  - memory at rest and with a 300-page CBR open;
  - page-turn latency (p95), and zoom smoothness on a 4K comic page.
- [ ] EPUB fidelity on the reference set (backlog R9.1): the Computer Graphics book (MathJax and
  figures), Arabic right-to-left, vertical Japanese, Middlemarch and a fixed-layout book. Record
  screenshot comparisons against the web reader in Chrome.
- [ ] Locators: open a position saved by the iPad; the same sentence must be on screen.

**SD0.3 — Decision (P0, S)**
- [x] `docs/adr/` gains "Desktop toolkit", with the numbers ([ADR 0005](../docs/adr/0005-desktop-toolkit.md):
  **Tauri 2**). Tauri is the default unless gpui is
  clearly better on size **and** within reach on EPUB fidelity, which section 2 doesn't expect.

## D1 — Local reader

### ED1.1 Opening books

**SD1.1.1 — Open a file (P0, S)**
As a reader, I want to open a book from my files and start reading.
- [x] From the command line (`monterrey book.epub`) and the library's **Open…** button (native
  dialog). Dropping files on the window and double-clicking an associated file (the `.deb`/`.rpm`
  register EPUB, CBZ and CBR) are wired up but **not yet tried by hand**. A native File menu is D3.
- [x] `.epub`, `.cbz` and `.cbr` are accepted; anything else gets a message, not a blank window.
  `.cb7` is still to do (P1).
- [x] A recently opened file reopens at the same position (checked: page 10 of Middlemarch
  survives a restart).
- [x] A second `monterrey book.epub` while the app is open opens the book in the running app
  (single instance over a Unix socket per data folder, `app/src/single.rs`; it hands over in about
  40 ms). Windows still starts a second app.

**SD1.1.2 — Local library (P0, M)**
- [x] Add one or more folders (**Add folder**). They are scanned for EPUB, CBZ and CBR, nested
  folders included; a rescan skips unchanged files (55 books: first scan 4.9 s warm, rescan 36 ms).
- [x] Folders are **watched** for changes while Desktop is open. A missing drive preserves its
  catalog and can be rescanned when it reconnects.
- [x] The Library screen is the web Library: covers, the cover-size slider, shelves, sort and
  search. Positions and statuses are stored locally (`state.json`).
- [x] A moved file keeps its identity and reading state: local book ids come from the file's
  content fingerprint.
- [x] Remove a folder from the Library without deleting its files or reading records.

### ED1.2 EPUB

**SD1.2.1 — Readium-compatible manifest in Rust (P0, M)**
- [x] The converter produces a manifest (metadata, reading order, resources, contents with
  `#fragment` progressions) and a positions list for every book in `tools/sample-library`
  (`cargo test -p monterrey-core`).
- [x] Compared with the server on all 19 EPUBs in the owner's library: identical page counts, word
  counts, contents (titles, levels, start positions, pages), authors, series and identifiers.
  The one difference is blank lines in one description. Rules learned: duplicate spine items
  stay; creators are authors unless their roles are only translator, editor, illustrator and the
  like; whitespace collapses once per title, keeping no-break spaces.
- [ ] Make that comparison an automated test in CI (it needs a running server).

**SD1.2.2 — Reading (P0, S)**
- [x] `EpubReader` runs unchanged against `monterrey://`: pagination, the near-black Night theme,
  line length and keeping your place were checked in the app. The page is now centred when
  Readium narrows it for line length (a `web/` fix that also applies in browsers).
- [ ] Check search, highlights, notes and the settings sidebar by hand in the app (the API is
  implemented and unit-tested, the UI not yet tried there).
- [ ] MathML, SVG, right-to-left and vertical text render as in the system browser engine.

### ED1.3 Comics

**SD1.3.1 — CBZ, CBR and CB7 (P0, M)**
- [x] Pages are listed in natural order (2 before 10), ignoring `__MACOSX` and other junk, and read
  on demand from the archive. A CBR is extracted once, in page order, to the cache folder.
- [x] Pages are downscaled in Rust to the width the reader asks for (`?w=`, rounded up to 160 px
  steps, cached as JPEG). Pages the `image` crate can't decode (AVIF) are served as they are.
- [x] `ComicReader` works unchanged (Akira 01.cbr: single page and turning checked). A CBR's page
  sizes are unknown until extracted, so two-page spreads can't spot wide pages there yet.
- [ ] CB7 (`sevenz-rust`, P1).
- [x] Licensing: `unrar` uses the UnRAR source, which allows extracting but not creating RAR files.
  That's fine for a reader. Every package ships UnRAR's licence (SD4.1).
- [x] Bound extracted comics, page variants and server covers to a shared 2 GiB disk cache. Evict
  the least recently used entries and remove local derivatives when a book leaves the library.

## D2 — Server

**SD2.1 — Find and sign in (P0, S)**
- [x] Servers on the network appear by name on the **Server** page (mDNS `_monterrey._tcp`, as
  on the iPad, preferring an advertised public URL, then IPv4). An address can also be typed;
  plain HTTP only for local addresses, as in the apps.
- [x] Sign-in uses the device flow (`client: "device"`), so the computer appears in the server's
  device list under its host name. The token is kept in the OS keychain (Secret Service on
  Linux, checked with KWallet; Keychain on macOS and Credential Manager on Windows are wired up but
  not built yet), never in a file. Without a keychain the sign-in lasts one session and the page
  says so. Signing out revokes the token on the server.
- [x] A revoked token shows "sign in again" and keeps the queue until the same account signs in.

**SD2.2 — Read and download (P0, M)**
- [x] The server's books appear in the same Library screen as the local ones, with a "Show books
  from" filter (everywhere, this computer, the server). Server-only books read through the
  server: EPUBs through its manifest and resources, comics through its page API (screen-sized
  pages), and PDFs through authenticated revision-checked byte ranges. Covers cache for offline.
- [x] **Download** on Book Detail saves the file to the data folder, checks it against the
  server's fingerprint (ETag), and links it to the server's id, so its reading state keeps
  syncing. If the same file is already in a library folder, that copy is linked instead.
  **Remove download** deletes only the managed copy after confirming its path.
- [x] Book Detail for a server book is cached for offline viewing and refreshed when online.
- [x] An unambiguous local fingerprint and size match links to the server catalog on sign-in,
  without copying or renaming the original file.
- [x] Downloads show byte progress and can be cancelled while transferring.

**SD2.3 — Sync (P0, M)**
- [x] Positions, statuses, last opened, highlights and notes, collections and reading settings
  (format v2) sync with the apps' rules: an offline queue (`server.json`), positions sent at most
  every 10 s per book, the newer write wins, refused changes retried with back-off, and the feed
  polled every 30 s while the app is open. Reading-speed samples go along with the next sync.
- [x] After signing in, this computer's earlier reading of books the server has is sent, and the
  newer side wins.
- [x] "Continue where you left off on <device>": a newer position from another device carries
  its device name, and the web reader's existing prompt offers it.
- [x] Checked against a real server (`core/tests/server_sync.rs`): sign-in, reading through the
  server, both directions of sync with a second device, settings, download and linking, and
  sign-out revoking the token. Offline queueing and catching up were checked in the app by
  stopping and restarting the server.
- [ ] A position saved on the iPad opens on the same sentence on the desktop, and back again.
  Text anchors round-trip with an automated second device, and Desktop renders the anchored
  text. The [physical iPad check](README.md#checking-sync-against-a-server) is still open.

## D3 — Desktop polish

**SD3.1 — Keyboard and menus (P1, S)**
- [x] The web reader's shortcuts work in the app (arrows, Space, Page Up/Down, `T`, `A`, `F`,
  `Esc`); they stay in the page, since one-key menu accelerators would take keys from text fields.
- [x] A native menu bar (decided with the owner: visible, not hidden), `app/src/menu.rs`:
  - **File:** Open… (Ctrl+O), Add Folder… (Ctrl+Shift+O), New Window (Ctrl+N), Open in New
    Window (Ctrl+Shift+N), Close Window (Ctrl+W), Quit (Ctrl+Q).
  - **Edit:** Find… (Ctrl+F), which searches the book in the reader and the library elsewhere.
  - **View:** Zoom In, Zoom Out and Actual Size (Ctrl+=, Ctrl+−, Ctrl+0; remembered), Full Screen
    (F11).
  - **Go:** Library (Alt+Home), Server, Back and Forward (Alt+←, Alt+→).
  - **Help:** Keyboard Shortcuts (Ctrl+/, a sheet listing them all), About.
  - On Linux there's no Copy or Paste item: WebKit handles those keys itself, and GTK menu items
    would take them from it. macOS gets the standard app and Edit menus (not built yet).
- [x] KDE's global menu module (`appmenu-gtk-module` in `GTK_MODULES`) made any menu bar recurse
  until the app crashed with a stack overflow. The app drops that module at start, so on KDE the
  menu bar stays in the window rather than moving to a global menu.
- [ ] Not tried by clicking: the menu items were driven through the same handler from a test
  page, and the shortcuts through GTK haven't been pressed by hand.

**SD3.2 — Windows and state (P1, S)**
- [x] Any number of windows (`app/src/windows.rs`). Ctrl+click or middle click on a book, or File ▸
  Open in New Window, gives a book its own window.
- [x] Window size, position and maximized state are remembered: the main window's own, and per
  book for a book's window. On Wayland the compositor places windows, so only sizes come back.
- [x] The reading-settings sidebar is remembered per book (open or closed), on the web too.
- [x] The windows open at quit come back at the next start, on the same pages, so the app opens on
  the last-read page.

**SD3.3 — Accessibility (P1, M)**
- [x] Reduce Motion follows the OS: with animations off in the desktop settings (GNOME, or KDE's
  animation speed, which it copies to GTK), WebKitGTK reports `prefers-reduced-motion` and page
  turns aren't animated.
- [x] High contrast follows GNOME's high-contrast switch (or the HighContrast GTK theme): the page
  uses the high-contrast colour tokens. KDE's high-contrast colour schemes don't reach GTK apps,
  so they don't change the page.
- [x] Linux screen-reader pass. The installed Ubuntu 22.04 build with Orca 42 passed spoken
  library and book-detail actions, reader and settings dialogs, EPUB annotation, comic page
  controls, PDF recovery, and reading notices. Keyboard focus returned after closing panels
  and stayed visible in all four reader themes. [Installed Orca smoke test](tools/orca-smoke-linux.sh)
- [ ] VoiceOver and Narrator wait for their platform checks. Reading PDF page text is tracked
  separately under PDF-3 in the [production backlog](../docs/legacy/desktop/backlog-prod.md).

**SD3.4 — Performance budgets (P0, S)**
- [x] `tools/perf-check.sh` builds a release binary with the `perf` feature (the measuring code
  isn't in the shipped app), reads Middlemarch to a page and quits, then starts three times
  and takes the medians. On the owner's machine (December 2026):

  | Measure | Median | Budget |
  |---|---|---|
  | Start to the last-read page | 956–974 ms (about 210 ms app and webview, 770 ms the page) | < 1000 ms |
  | Frames per second while turning | 63 (p95 frame 17 ms, 0–1 late frames of 82) | ≥ 55 |
  | Memory at rest after 20 turns | 342 MB | ≤ 407 (D0's 339 MB + 20%) |

  Start-up has little room: nearly all of it is the web reader opening the book, so the next
  gains are in `web/` (loading the reader alongside the book's details didn't help).
- [x] CI runs the check on Linux (the Desktop job, under Xvfb), checked locally with
  `tools/ci-local.sh desktop`. Times there depend on the runner, so they're reported (in the
  Debian container: 934 ms, 63 fps). Memory fails the build against a CI baseline: software
  rendering under Xvfb used 452 MB there, so the CI budget is 540 MB (452 + 20%). Recalibrate it
  after the first run on GitHub's runners.

## D4 — Packaging and release

**SD4.1 — Linux (P0, M)**
- [x] `.deb` and `.rpm` (6.1 MB each), built on Ubuntu 22.04 in Docker (`make desktop-packages`).
  Built on CachyOS, the binary needed glibc 2.39 and didn't start on Debian 12; now it needs only
  2.34. Each was installed in a clean container and opened a book: Ubuntu 22.04 and 24.04,
  Debian 12, Fedora 42.
- [x] An Arch `PKGBUILD` (`monterrey-desktop-git`, 6.0 MB), built with `makepkg` in a clean Arch
  container, checked with `namcap`, installed and run. It can't be published to the AUR while
  the repository is private and has no licence (namcap reports the missing licence file).
- [x] A Flatpak (`dev.monterrey.Monterrey`, GNOME 51 runtime, 5.4 MB bundle) built in Docker
  (`make desktop-flatpak`), installed and run. It can read the home folder, `/media`, `/run/media`
  and `/mnt` (library folders), and has the network and the keyring. Flathub would need vendored
  Cargo and npm sources and an app ID on a domain we own.
- [x] Fixed on the way:
  - The `.desktop` file had `Exec=monterrey` without `%F`, so double-clicking a book opened the
    app but not the book.
  - The 2x icon went to a folder icon themes ignore.
  - The reader's fullscreen button was a `⛶` character that most Linux fonts lack; it's now
    drawn as an SVG.
  - All packages now share one `.desktop` file, AppStream metadata and UnRAR's licence
    (`packaging/`). This settles the UnRAR licensing note under risks.
- [ ] Not tried on a real desktop yet: icons in the launcher and dock, file associations from a
  file manager, and the Flatpak's file dialog.
- [x] AppImage is not offered, because it would bundle WebKitGTK (70+ MB).

**SD4.2 — Windows and macOS (P1, M)**
- [ ] Windows: an `.msi` that uses the system's WebView2 (preinstalled on Windows 10 and 11).
- [x] macOS: a universal `.dmg` for local testing with Apple Silicon and Intel slices,
  an ad-hoc app signature, and Finder document types. [macOS package](README.md#macos-package)
- [ ] Sign the macOS release with Developer ID and notarize it. Run the remaining clean-install
  and accessibility checks.

**SD4.3 — Updates (P2, S)**
- [ ] The Tauri updater with signed releases, or the system package manager on Linux.

---

## 5. Risks

| Risk | Mitigation |
|---|---|
| WebKitGTK differs by distro (version, MathML, performance) | Build against the oldest supported WebKitGTK 4.1; run the web reader's Playwright WebKit suite; add a fidelity check on CachyOS and one Debian/Ubuntu LTS. |
| Rust EPUB-to-manifest output drifts from the server's | The comparison test against the server on the whole sample library (SD1.2.1) runs in CI. |
| Large comics are slow in a webview | Rust-side downscaling and prefetching; measure in D0; fall back to a native comic view if it fails the budget. |
| CBR licensing (UnRAR) | Extract-only use is allowed; every package ships UnRAR's licence (SD4.1). Offer CB7 and CBZ as open alternatives. |
| The `web/` front-end grows desktop-only branches | All differences go in the platform adapter; reader components stay shared and tested once. |

## 6. Open questions

- **Repository layout:** a `desktop/` folder in this repo (shares `web/`, `design/` and the sample
  library) or a separate repository? This plan assumes `desktop/` here.
- **Server-side CBR:** backlog R5.4 adds CBR to the server. The Rust CBR code could become a small
  library both use, or the Go server uses its own. Decide before D2.
- **Should the desktop app also serve its library to the iPad** (a mini server)? Not planned; the
  Docker server is the shared library.

## 7. References

- gpui-component's optional `WebView` (wry): <https://longbridge.github.io/gpui-component/docs/components/webview>
- gpui-wry, described by its author as experimental: <https://docs.rs/crate/gpui-wry/0.5.0>
- Blitz, the experimental HTML/CSS engine behind Dioxus Native: <https://github.com/DioxusLabs/blitz>
- Tauri webview versions (WebKitGTK 4.1 on Linux): <https://v2.tauri.app/reference/webview-versions/>
- Tauri AppImage size (bundles WebKitGTK): <https://v2.tauri.app/distribute/appimage/>
- Readium positions rule (archive entry length ÷ 1024): go-toolkit
  `pkg/parser/epub/positions_service.go`, `RecommendedReflowableStrategy`
