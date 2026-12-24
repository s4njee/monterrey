# Monterrey Desktop production backlog

> **Archived 15 December 2026.** Kept for its history and evidence. Open work moved to the
> single [backlog.md](../../../backlog.md), which cites these story ids. Links were updated for the move; the
> text is otherwise unchanged.

Source review of the working tree on 2026-12-04. Nothing was built, installed or run for this review; every test named below is a test to run.

**Evidence labels**

- **Source**: read in the code or config during this review.
- **Recorded**: a result written down in the repo ([README](../../../desktop/README.md), [plan](../../../desktop/plan.md), [backlog](backlog.md), [PDF spike notes](../../../desktop/spike/pdf/README.md), [ADR 0005](../../adr/0005-desktop-toolkit.md)); not rerun.
- **Needs installed-app test**: not verifiable from source or records; requires a packaged build on a real system.

P0 gates the first release, P1 deepens the reader and expands platform coverage, and P2 tracks the longer-term parity roadmap. S is under a day, M a few days, and L a week or more. [Desktop plan](../../../desktop/plan.md)

**Review limits**

- The repo-root `Makefile`, root `plan.md`/`backlog.md`, `server/`, `tools/sample-library/` and `web/node_modules/` were outside the readable directories. `make desktop-*` targets are cited as the README documents them.
- [discovery.rs](../../../desktop/core/src/discovery.rs), [remote.rs](../../../desktop/core/src/remote.rs), the sync half of [server.rs](../../../desktop/core/src/server.rs), [PdfPage.tsx](../../../web/src/reader/PdfPage.tsx), [ReaderShell.tsx](../../../web/src/reader/ReaderShell.tsx) and [LibraryPage.tsx](../../../web/src/pages/LibraryPage.tsx) were read by outline or search only.

**References**

- Calibre provides the capability baseline for reading, library management, conversion, editing and distribution. [Calibre manual](https://manual.calibre-ebook.com/)
- SimpleComicReader provides the interaction model. It is a minimal, folder-first Windows comic reader for CBR, CBZ, CBT and CB7. [SimpleComicReader project](https://github.com/gigaherz/SimpleComicReader)

---

## 1. Product, first-release gate and current state

### 1.1 Product definition

Monterrey Desktop is a small, local-first reader for DRM-free books, documents and comics.

- **Open directly.** Open a file by double-click, drag and drop, the Open dialog or `monterrey <path>` and resume at its saved position. Opening a folder shows its books with a one-step way to resume. Both work offline without an account.
- **Page first.** The default reader shows the page. Catalog, metadata editing, conversion and server tools appear only when asked for.
- **Library by reference.** Books stay where the user keeps them. The app stores an index and reading state in its data folder and never moves or rewrites a book unless asked.
- **Server optional.** A Monterrey server adds streaming, downloads and sync. Signing out or being offline never blocks local reading.
- **Small.** The system webview and a 20 MB cap on the binary and every installer.

**Scope decisions to record in [plan.md](../../../desktop/plan.md)** (item REL-1):

- The plan's "Not goals" still list PDF, metadata editing and library management beyond folders. [backlog.md](backlog.md) already reversed PDF. This backlog reverses the other two, in stages.
- DRM stays out of scope.
- Use the optional Monterrey server for library sharing and cross-device access. Track setup and interoperability in R5.

### 1.2 First-release gate (Linux)

The first release ships when all of these hold on the `.deb`, `.rpm`, Arch and Flatpak artifacts:

1. A fresh install with networking disabled opens one EPUB, PDF, CBZ and CBR by every entry point, turns pages, quits, and reopens at the saved position.
2. A hostile publication cannot reach `/api/local/*`, other books, the filesystem or the network (SEC-1), and cannot exhaust memory or disk (SEC-2).
3. Reading state survives restart, upgrade, a crash, a full disk and a corrupt state file without silent loss (DATA-1, CRASH-1).
4. Every P0 item in 3.2 is closed and every gate in section 5 marked "R1" passes.
5. The project has a stated licence, the packages carry third-party notices, and the artifacts are signed with published checksums (LIC-1, REL-1).

macOS and Windows are not part of this gate (milestone R3).

### 1.3 Current state

| Area | Implemented (Source) | Partial | Missing |
|---|---|---|---|
| Shell | Custom `monterrey://` scheme with no localhost port and no IPC commands ([main.rs](../../../desktop/app/src/main.rs) `serve`); separate shell and publication policies ([security.rs](../../../desktop/app/src/security.rs)); native Open and folder dialogs; drag and drop; menu bar ([menu.rs](../../../desktop/app/src/menu.rs)); multi-window, geometry, zoom and session restore ([windows.rs](../../../desktop/app/src/windows.rs)); keychain ([keychain.rs](../../../desktop/app/src/keychain.rs)) | Single instance is Unix-only ([single.rs](../../../desktop/app/src/single.rs) has a no-op `not(unix)` stub). Cold-launch failures are queued to the page (`OpenEvents`) but shown as an 8-second toast naming the first failure ([DesktopActions.tsx](../../../web/src/components/DesktopActions.tsx) `DesktopChrome`) | Log file; crash-loop guard; updater |
| Local library | Fingerprint ids, folder scan, unchanged-file skip, moved-file relink ([store.rs](../../../desktop/core/src/store.rs) `add_file`, `scan_folder`); shelves, collections, five sorts, title/author/series filter ([api.rs](../../../desktop/core/src/api.rs) `list_books`) | Rescan and remove-folder exist only as API routes; no caller was found in `web/src` | Folder watching; removing a single book; metadata editing; tags; backup |
| Persistence | `library.json`, `state.json`, `windows.json`, written through a temp file and rename (`write_atomic`) | No schema version (only `EXTRACT_VERSION` for re-extraction); no fsync; most write errors are discarded (`update_state`, `put_book` use `let _ =`); an unparseable file is renamed `.json.broken` and the app starts empty with only a stderr line (`read_json`) | Migrations; user-visible recovery; export and import |
| EPUB | Rust manifest and positions matching go-toolkit rules ([epub.rs](../../../desktop/core/src/epub.rs)); Readium navigator 2.16.1; search, highlights, notes, Markdown notes export, typography, themes, Wiktionary lookup ([EpubReader.tsx](../../../web/src/reader/EpubReader.tsx), [NotesPanel.tsx](../../../web/src/reader/NotesPanel.tsx)) | Fixed layout: the web reader has fit and zoom ([fixedLayout.ts](../../../web/src/reader/fixedLayout.ts)), but nothing in `core/src` parses `rendition:layout` or emits `layout`, so local fixed-layout books take the reflowable path | Bookmarks; read-aloud; offline dictionary |
| PDF | Bounded range reads up to 1 MiB with revision checks ([pdf.rs](../../../desktop/core/src/pdf.rs) `pdf_file`, `byte_range`); worker-based inspection queue (`claim_pdf`); canvas pages, layouts, zoom, resume ([pdfBook.tsx](../../../web/src/reader/pdfBook.tsx), [ComicReader.tsx](../../../web/src/reader/ComicReader.tsx)); XFA off and no PDF script sandbox bundled ([pdfDocument.ts](../../../web/src/reader/pdfDocument.ts), [vite.config.ts](../../../web/vite.config.ts)) | Password PDFs are rejected at import with a message ([pdfInspector.ts](../../../web/src/reader/pdfInspector.ts)). Linux packages don't register PDF; the macOS config does ([tauri.macos.conf.json](../../../desktop/app/tauri.macos.conf.json)) | Outline, text layer, selection, find, accessible text, covers, annotations, server PDFs |
| Comics | CBZ and CBR, natural order, ComicInfo, on-demand pages, JPEG downscale cache ([comic.rs](../../../desktop/core/src/comic.rs), [images.rs](../../../desktop/pictures/src/lib.rs)); single, spread, vertical-scroll layouts, RTL from ComicInfo, zoom 1–4× by Ctrl+wheel or pinch, seek preview ([ComicReader.tsx](../../../web/src/reader/ComicReader.tsx)) | CBR page sizes are unknown after the first page, so wide-page spread detection fails. A failed extraction marks every page done and stays cached (`extract_rar`, `Core::comic`). AVIF and BMP pass through at full size | CB7, CBT, image folders, direction override, fit modes, thumbnail grid, cache limit |
| Server | Discovery, device sign-in, proxy reading, downloads, queue-based sync ([server.rs](../../../desktop/core/src/server.rs)) | Remote PDFs are listed, but the reader refuses them and `download` names every non-EPUB `.cbz` | PDF streaming and download; download progress; fingerprint linking on sign-in |
| Tests and CI | Core unit and integration tests ([sample_library.rs](../../../desktop/core/tests/sample_library.rs), [local_pdf.rs](../../../desktop/core/tests/local_pdf.rs)); CI runs fmt, clippy, tests, binary size and a perf report ([ci.yml](../../../.github/workflows/ci.yml) `desktop` job) | Sample-library tests print "skipping" and pass when fixtures are absent. [server_sync.rs](../../../desktop/core/tests/server_sync.rs) skips without a server. CI enforces memory only (`PERF_REPORT_ONLY=1`) | Package builds, bundle sizes, webview smoke, macOS and Windows runners, Playwright `web/e2e` in CI |

**Recorded test evidence (not rerun)**

- Each Linux package installed in a clean container and opened a book under Xvfb: `.deb` on Ubuntu 22.04, 24.04 and Debian 12; `.rpm` on Fedora 42; Arch; Flatpak ([README](../../../desktop/README.md), [plan SD4.1](../../../desktop/plan.md#d4--packaging-and-release)).
- An offline Ubuntu 22.04 `.deb` with WebKitGTK 2.50.4 rendered text, JPEG 2000 and 53 MB PDFs and passed the local PDF reader smoke, including restart at the saved page ([spike notes](../../../desktop/spike/pdf/README.md#packaged-linux-check)).
- Manifests matched the server on 19 EPUBs, compared by hand ([plan SD1.2.1](../../../desktop/plan.md)).
- EPUB performance on the owner's machine: 956–974 ms to the last-read page, 63 fps, 342 MB ([plan SD3.4](../../../desktop/plan.md)).
- Sync against a real server, and offline queue catch-up in the app ([plan SD2.3](../../../desktop/plan.md)).

**Still needing installed-app tests**

- File-manager "Open with", launcher and dock icons, the Flatpak file dialog.
- Menu items and GTK accelerators by hand.
- Drag and drop.
- EPUB search, highlights, notes and settings in the packaged app.
- MathML, SVG, RTL and vertical text.
- Orca.
- EPUB and comic reading with networking disabled.
- The iPad locator round trip.
- Everything on macOS and Windows.

### 1.4 Documented constraints

- **Size.** 20 MB for the binary and every installer, counted as 20,000,000 bytes ([size-check.sh](../../../desktop/tools/size-check.sh)).
  - The README's "9.9 MB binary, 5.4–6.1 MB packages" predates PDF.js. The spike records 12.12 MB and an 8.31 MB `.deb` for the standard build. Update the README (REL-1).
  - CI checks the binary only; no bundle is built there.
  - Every new decoder (7z, tar, AVIF) spends from roughly 8 MB of headroom.
- **Linux.**
  - Recipes exist for `.deb` and `.rpm` ([linux-packages.sh](../../../desktop/tools/linux-packages.sh), built on Ubuntu 22.04), Arch ([PKGBUILD](../../../desktop/packaging/arch/PKGBUILD)) and Flatpak ([manifest](../../../desktop/packaging/flatpak/dev.monterrey.Monterrey.yml), GNOME 51).
  - Nothing is signed and nothing is published.
  - AUR and Flathub are blocked by the private repo, non-vendored Flatpak sources and an app-ID domain.
  - AppImage is excluded because it would bundle WebKitGTK.
  - The Flatpak grants home, `/media`, `/run/media`, `/mnt`, network and the keyring.
- **macOS.**
  - A universal `.dmg` recipe ([macos-package.sh](../../../desktop/tools/macos-package.sh)) and a Launch Services smoke script ([macos-smoke.sh](../../../desktop/tools/macos-smoke.sh)) exist. The minimum is macOS 15.0.
  - No build or smoke result is recorded.
  - Signing defaults to ad hoc (`APPLE_SIGNING_IDENTITY=-`). Notarization needs a paid developer account.
  - The smoke script needs a `pdf-spike` build, so it does not test the artifact that ships.
- **Windows.**
  - Not started. Bundle targets are `["deb", "rpm"]`, and there is no Windows config.
  - Only stubs exist: the keychain dependency, `windows_subsystem`, and the single-instance no-op.
- **Webviews.** WebKitGTK 4.1 on Linux, WKWebView on macOS (the macOS build aliases PDF.js to its legacy build), WebView2 on Windows. ADR 0005 lists macOS and Windows measurements as still open.
- **Performance budgets** ([perf-check.sh](../../../desktop/tools/perf-check.sh)): EPUB resume and turns, PDF and comic first pages, settled RSS and repeated reader cleanup. The [Ubuntu 24.04 reference](../../../desktop/PERFORMANCE.md) sets provisional CI memory limits. Hosted-runner calibration is pending.
- **Licensing.** Monterrey's own code is [MIT-licensed](../../../LICENSE). Packages install [third-party notices](../../../desktop/packaging/THIRD_PARTY_NOTICES.txt) and [UnRAR's separate licence](../../../desktop/packaging/UnRAR-license.txt). UnRAR permits extraction, not RAR creation.

---

## 2. Calibre parity matrix

The matrix maps Calibre workflows to Monterrey milestones. The viewer keeps its folder-first workflow as catalog and publishing tools grow. [Calibre viewer](https://manual.calibre-ebook.com/viewer.html) · [Calibre library workflows](https://manual.calibre-ebook.com/gui.html)

| Calibre area | Monterrey today | Intended parity | Milestone |
|---|---|---|---|
| Direct opening and formats | CLI, dialog, drop and second-launch hand-off; EPUB, PDF, CBZ, CBR. Linux associations omit PDF | Any supported file or folder opens straight into reading; add CB7, CBT, image folders, then text formats | R1: OPEN-1, OPEN-2, PDF-1. R2: CMX-2, CMX-3. R4: FMT-1 |
| Reader features | Reflowable EPUB with typography, search and annotations. PDF and comics have page images with zoom and layouts | Outline, find and selection in PDF, bookmarks, comic fit modes and thumbnails, read-aloud and offline dictionary | R2: RDR-*, PDF-*, CMX-*. R4: TTS-1, DICT-1 |
| Library management | Folders by reference, shelves, collections, sorts | Rescan, watch and remove folders, hide a book, reveal it in the file manager, and keep source files in place | R1: LIB-1. R2: LIB-2, LIB-5. R4: LIB-6 |
| Metadata and covers | Read-only OPF, ComicInfo and PDF title. Covers for EPUB and comics | Local edits, optional write-back, bulk metadata and cover lookup | R2: LIB-3, PDF-5. R4: EDT-1. R5: META-1 |
| Catalog and text search | Library filter on title, subtitle, authors and series. In-book EPUB search | Fielded filters, PDF find, cross-library full text, virtual libraries and catalog export | R2: LIB-4, PDF-3. R4: FTS-1. R5: CAT-1 |
| Conversion | None | Repackage comic archives and folders as CBZ, then offer bulk DRM-free conversion with presets and a job queue | R4: CNV-1, CNV-2. R5: CNV-3 |
| Ebook editing | None | Metadata write-back and an optional content editor with validation and comparison | R4: EDT-1. R5: EDT-2 |
| Device transfers | None | Send to a folder or mounted device, then evaluate MTP support | R4: DEV-1. R5: DEV-2 |
| Content server and sync | Client of a Monterrey server for EPUB and comics | PDF and progress sync, then catalog sharing and browsing through the optional server | R2: SRV-2, SRV-3, SRV-4. R5: SRV-5 |
| News recipes | None | Opt-in scheduled feeds and a documented path to custom recipes | R5: NEWS-1 |
| Plugins and CLI | CLI takes files and folders only | Scriptable subcommands and scoped extensions | R4: CLI-1. R5: EXT-1 |
| Backup and migration | None; JSON files in the data folder | Versioned schema, export and import, import from a Calibre library folder | R1: DATA-1. R2: BKP-1. R4: MIG-1 |

---

## 3. Roadmap

### 3.1 Milestones and critical path

| Milestone | Outcome | Priority |
|---|---|---|
| **R1** Linux first release | Signed, offline-verified packages for four formats | P0 |
| **R2** Reader and library depth | PDF text and outline, comic formats and folder reading, catalog tools, backup | P1 |
| **R3** macOS and Windows | Signed, notarized installers with updates | P1 |
| **R4** Interoperability and advanced reading | Conversion, more formats, write-back, device copy, CLI | P2 |
| **R5** Broader Calibre workflows | Bulk catalog operations, publishing tools, device integration, library sharing, news and extensibility | P2 |

Critical path for R1:

```text
FIX-1 ─┬─ SEC-1 ─┐
       ├─ SEC-2 ─┤
       ├─ EPUB-1 ┼─ VER-1 ─┐
       ├─ CMX-1 ─┘         ├─ CI-1 ─ PKG-1 ─ REL-1
DATA-1 ─ CRASH-1 ──────────┤
PDF-1 ─────────────────────┘
LIC-1 (MIT selected) ─────────────────────── REL-1
```

FIX-1 and DATA-1 start first. LIC-1 is a decision with no code dependency and should start on day one because it blocks REL-1. Everything else in R1 can run beside the path.

### 3.2 R1: shippable Linux first release (P0)

**FIX-1: Fixture set and tests that cannot skip** (P0 · M · complete)

- The offline set covers reflowable EPUB 2 and 3, fixed layout, benign scripted content and remote references, text and nested PDF outlines, rotated scans, the existing locked PDF, nested CBZ pages and ComicInfo, and both RAR5 layouts. Tests create malformed and truncated inputs from the fixture bytes. [Fixture set](../../../desktop/core/tests/fixtures/README.md)
- Rust verifies native CBR classification, solidity and cold page delivery. The compile-time fixtures fail the build when missing, and the Desktop CI job requires the larger sample library. [Core fixture tests](../../../desktop/core/tests/reader_fixtures.rs) · [Sample-library tests](../../../desktop/core/tests/sample_library.rs) · [CI workflow](../../../.github/workflows/ci.yml)
- PDF.js verifies selectable text, outlines, rotation, password handling and truncated PDFs. The small limit fixture is ready for the configurable entry-count and image-size checks in SEC-2. [PDF fixture tests](../../../web/src/reader/pdfFixtures.test.ts)

**Status report.** Desktop Rust tests passed with the sample library required, and all 75 web tests passed. A separate local smoke test opened two EPUBs, two CBZs and one RAR-backed CBR from the mounted libraries. The repository fixtures are synthetic.

**SEC-1: Isolate publication content from the app and its API** (P0 · M · after FIX-1 · complete for Linux)

- The custom protocol sends separate CSPs for the shell and raw publication responses. Readium frames disable publication scripts and scope resource loads to their book and bundled reader fonts. [Native policies](../../../desktop/app/src/security.rs) · [Reader policies](../../../web/src/reader/desktopPublication.ts)
- Desktop EPUBs keep in-book links active and strip navigation from external links. The native navigation guard admits app pages and the reader's internal frames. [Navigation guard](../../../desktop/app/src/windows.rs)

**Status report.** On the installed Ubuntu 22.04 test package with WebKitGTK 2.50.4, the publication smoke verified blocked requests to app endpoints, other books, a local fixture file and a remote origin. Book images, styles, fonts and saved highlights passed. The packaged PDF.js reader smoke passed import, rendering and restart. Web tests passed 77 of 77. The broader format and package matrix remains in VER-1, PKG-1, MAC-1 and WIN-1. [Smoke test](../../../desktop/spike/pdf/README.md#publication-isolation-smoke-test)

**SEC-2: Bound untrusted archives and images** (P0 · M · after FIX-1 · complete)

- The desktop core checks local EPUB, CBZ and CBR imports against 8,192 entries, 64 MiB per entry and 2 GiB of expanded data per archive. It bounds ZIP directory metadata, streams RAR output into capped buffers, and caps the RAR dictionary at 64 MiB. [Archive limits](../../../desktop/core/src/archive.rs) · [RAR reader](../../../desktop/core/src/rar.rs)
- Raster pages are limited to 24 megapixels and 16,384 pixels per side. EPUB indexing bounds markup, reading positions and TOC nesting. An out-of-limit page reports the reason in the desktop reader. [Image limits](../../../desktop/pictures/src/lib.rs) · [EPUB indexing](../../../desktop/core/src/epub.rs)
- Boundary checks cover count, entry size, total size, image dimensions and ZIP64. Parser tests cover `Epub::open`, `ComicInfo::parse`, `byte_range` and `percent_decode` on truncated or edge-case inputs. [Core fixture tests](../../../desktop/core/tests/reader_fixtures.rs)

**Status report.** One EPUB, one CBZ and one RAR-backed CBR from the mounted libraries opened through the desktop core. A 23.32-megapixel JPEG peaked at 105.6 MiB RSS while generating covers and loading a scaled comic page, below the 256 MiB single-operation test budget. This measures the desktop core in isolation. The installed Ubuntu 22.04 test package passed the solid CBR, EPUB isolation and PDF reader smoke checks. Its 12.36 MB binary and 8.43 MB installer fit the 20 MB budget. Web tests passed 77 of 77.

**DATA-1: Versioned, durable, recoverable state** (P0 · M)

- `library.json`, `state.json`, `server.json` and `windows.json` carry a schema version. Opening a newer version than the app understands is refused without overwriting.
- Writes fsync before rename. A failed write keeps the last valid file and shows a persistent notice. Tests cover a read-only data folder and a full disk.
- A corrupt file triggers a visible recovery screen offering the last backup (keep one previous generation).
- Upgrade test: a 0.1.0 profile opens in the release build with positions, highlights, collections and settings intact.
- Covers the persistence checks in old backlog S3: two windows on one title, a moved file, a read-only source folder.

**Status report.** Implemented and verified on Linux. The four profile files share a versioned store that syncs each new file before replacing it and retains one previous generation. Newer schemas block the app without modification. Corrupt files surface a recovery screen, and failed saves keep the last good data and leave a visible warning. The packaged 0.1.0 upgrade preserved positions, highlights, collections, reader settings and window settings. The package also passed checks for two windows on one title, a read-only data folder, a genuinely full test filesystem and backup restoration after relaunch. Core tests covered moving a book and reading from a read-only source folder. macOS and Windows package validation remains under PKG-1. [Core tests](../../../desktop/core/tests/profile.rs) · [Packaged smoke](../../../desktop/tools/profile-smoke-linux.sh)

**CRASH-1: Local log and crash-loop guard** (P0 · S · after DATA-1)

- A size-capped log file in the data folder, never uploaded.
- After an unclean exit, the next start opens the library instead of the session and says why.
- A stale restored window for a missing book shows a route back to the library (old backlog S3).

**Status report.** Implemented. The local `monterrey.log` rolls at 128 KiB and records diagnostic events without publication paths, credentials or uploads. The installed Linux package preserved the last reading position after two forced exits, returned a killed WebKit renderer to the library, and linked a missing restored book back to the library. A separate process-kill test interrupted a backup write and reopened the last committed state with both generations intact. The Windows target passed a cross-compilation check. Native macOS and Windows runtime verification remain in the package matrix. [Packaged crash smoke](../../../desktop/tools/crash-smoke-linux.sh)

**OPEN-1: Every open result is visible** (P0 · S)

- A multi-file open reads the first book and lists every other success and failure in a dismissible "Opened" panel on the library. It is not a timed toast.
- The same result appears for the dialog, the menu, drop, CLI, a second launch and a cold launch.
- Tested with Unicode names, spaces, and mixed valid and invalid selections.

**Status report.** Implemented. The first readable file opens and the library keeps the full result list until dismissal or quit. A PDF stays marked as checking until inspection succeeds or reports a failure. The installed Linux package passed cold and forwarded command-line launches, the native picker, the File menu shortcut, and real drag and drop with mixed valid and corrupt files whose names included spaces and Unicode. It also passed cancellation, all-failure, delayed PDF failure and panel retention after reloading. The Windows target passed a cross-compilation check. [Packaged open smoke](../../../desktop/tools/open-smoke-linux.sh)

**OPEN-2: Folder-first open** (P0 · M · after OPEN-1)

- `monterrey <folder>` and a dropped folder land on that folder's books, with the last-read one offered as "Continue" and one keypress to start it.
- A fresh install opens on Open File and Add Folder. With no network, no keyring and an expired server account, both stay usable (old backlog S3).

**Status report.** Implemented. Opening a folder takes you to its own shelf, including nested books. Continue is scoped to that folder and gets keyboard focus on arrival. The installed Linux package passed a cold folder launch, a real folder drop, switching between saved folders, and resuming page two with one Enter press. A fresh profile showed Open File and Add Folder, and both native dialogs worked with the network disabled, no system keyring and an expired server account. The Windows target passed a cross-compilation check. [Offline folder smoke](../../../desktop/tools/folder-smoke-linux.sh)

**LIB-1: Rescan and remove-folder controls** (P0 · S)

- The library shows its folders with book counts, a Rescan action and a Remove action, wired to `POST /api/local/rescan` and `DELETE /api/local/folders`.
- An unmounted folder is shown as unavailable, and its books are kept. Rescans only prune missing files after verifying the source and completing traversal.

**Status report.** Implemented. The installed Linux package kept every book and showed the folder as unavailable when a real bind mount disappeared but left an empty directory. Reconnecting it let Rescan report two additions and one deletion. Remove left the source files intact, and re-adding the folder recovered the saved position. Core tests also covered unverified legacy folders and overlapping registrations. The Windows target passed a cross-compilation check. [Packaged mount smoke](../../../desktop/tools/library-folder-smoke-linux.sh)

**EPUB-1: Fixed-layout EPUBs open as fixed layout** (P0 · M · after FIX-1)

- `Epub::open` reads `rendition:layout` and the pre-EPUB 3 equivalents. Book detail carries `layout: "fixed"`, and the manifest matches the server's for the same file.
- The fixed-layout fixture opens with the fit and zoom controls and resumes on the same page.

**Status report.** Implemented. The desktop recognizes EPUB 3 rendition metadata and EPUB 2 Apple and Kobo display options, assigns one position per linear page, and preserves older bookmarks as it refreshes the index. The shared manifest fields and positions matched the server for both fixture books. The installed Linux package rendered both fixtures, fit them to page width, zoomed to 125%, and reopened the actual saved page after quitting, with the fit and zoom restored. The Windows target passed a cross-compilation check. [Packaged fixed-layout smoke](../../../desktop/tools/epub-fixed-smoke-linux.sh)

**CMX-1: CBR failure recovery** (P0 · S · after FIX-1)

- A truncated or corrupt CBR yields an actionable page error. Retry re-extracts; today the failed `Comic` stays in `Core::comics` with every page flagged done.
- An interrupted extraction is resumed or restarted cleanly on the next open.
- The per-page wait (60 s today) shows progress and can be cancelled.

**Status report.** Implemented. Local CBRs show how many pages have been extracted and offer Cancel while waiting. Retry starts a fresh extraction without reopening the reader, and interrupted runs never serve unfinished cache files. The installed Linux app passed cancellation and retry, recovery after killing the app mid-extraction, and page retry after replacing a truncated archive. Core tests covered damaged files, ordinary and solid RAR, and a CBR from the RAID library. The Windows target passed a cross-compilation check. [Packaged CBR recovery smoke](../../../desktop/tools/cbr-recovery-smoke-linux.sh)

Cancellation, interruption recovery and retry passed again with the CMX-2 through CMX-6 reader.

**DATA-2: Cache limits** (P0 · S)

- `rar/`, `pages/` and `server-covers/` in the cache folder are capped (proposal: 2 GB, least recently used first). Old PDF and comic entries are removed when a book leaves the library.
- Open item from plan SD1.3.1.

**Status report.** Implemented a shared 2 GiB cap with least-recently-used eviction across all three cache folders. Active CBR extractions are protected, and an evicted comic rebuilds its cache on demand. The installed Linux package brought a seeded cache back under budget, retained a newer offline cover, and removed PDF and comic derivatives when their shelf was removed. The original files and the saved bookmark survived removal and re-add. The Windows target passed a cross-compilation check. [Packaged cache budget smoke](../../../desktop/tools/cache-budget-smoke-linux.sh)

**SRV-1: Remote PDFs fail safely** (P0 · S)

- Book detail for a server PDF explains that it can't be read or downloaded yet and offers no Download button. Today `download` would save it as `.cbz` and report an unreadable file.
- A server smoke run confirms EPUB and comic streaming still work (old backlog S4).

**Status report.** Implemented. Server-only PDFs remain visible, but their details explain the limitation and offer neither Read nor Download. A direct reader link shows the same notice, and direct file and download requests are rejected without creating a download. The installed Linux package streamed an EPUB and rendered both CBZ and CBR pages from a real server. A CBR download kept its archive extension, and the local PDF reader still passed its regression smoke. [Packaged server formats smoke](../../../desktop/tools/server-formats-smoke-linux.sh)

SRV-2 supersedes the reading restriction for compatible servers. The SRV-1 fallback is still tested with a legacy catalog that has no revision or byte size.

**PDF-1: Linux PDF association and descriptions** (P0 · S)

- `application/pdf` is added to `fileAssociations` in [tauri.conf.json](../../../desktop/app/tauri.conf.json), `MimeType` in [monterrey.desktop](../../../desktop/packaging/linux/monterrey.desktop) and `<mediatype>` in the [AppStream file](../../../desktop/packaging/linux/dev.monterrey.Monterrey.metainfo.xml).
- Summaries and the PKGBUILD description mention PDF.
- Monterrey appears under "Open with" for PDF without becoming the default.

**Status report.** Implemented. Linux file associations, AppStream metadata and the Arch package description now include PDF. Both the `.deb` and `.rpm` advertise PDF support. In Thunar, **Open With Monterrey** rendered a PDF on cold launch and forwarded a second PDF to the running app. The existing default PDF viewer remained selected throughout. [Packaged PDF Open With smoke](../../../desktop/tools/pdf-open-with-smoke-linux.sh)

**VER-1: Installed-app regression pass** (P0 · M · after SEC-1, SEC-2, EPUB-1, CMX-1)

- **EPUB:** bundled fonts and images, chapter navigation, search, typography changes, highlight and note restore, keyboard-only use, focus return from panels, a book with remote references read offline.
- **Comics:** nested paths, `2` before `10`, ComicInfo cover, RTL spreads, vertical scroll, each image format, solid RAR with cold and warm cache.
- **PDF:** the existing reader smoke ([run-linux.sh](../../../desktop/spike/pdf/run-linux.sh) `reader`).
- **Shell:** every menu item clicked, every accelerator pressed, drag and drop, Open With from a file manager, cold and running.
- Results are recorded per package in the release notes.

**Status report.** Passed on fresh `.deb` and `.rpm` installs under X11, offline. EPUB, CBZ, solid CBR (cold and warm), PDF, every native menu action and accelerator, drag and drop, and cold and running Thunar PDF opens passed. The run fixed EPUB search focus, Ctrl+W in secondary Linux windows, and AVIF rendering on WebKitGTK builds without native decoding. Arch, Flatpak and the real desktop matrix remain under PKG-1. [Per-package release notes](../../../desktop/RELEASE_NOTES.md)

**A11Y-1: Keyboard and screen-reader pass** (P0 · M · after VER-1)

- With Orca: library, book detail, reader controls, dialogs, notices and error recovery are announced and operable (open in plan SD3.3).
- Every reader action has a key. No focus trap. Visible focus in all four themes.

**Status report.** Passed on an installed Ubuntu 22.04 `.deb` with Orca 42 and physical X11 keyboard input. Orca spoke the library and book-detail actions, reader dialogs, theme choices, comic navigation, the damaged-PDF reason and retry action, and the last-page notice. Keyboard-only EPUB selection and note saving, PDF zoom and panning, Escape and focus return, and focus rings in Paper, Sepia, Dusk and Night passed. Reading PDF body text remains in PDF-3. [Regression runner](../../../desktop/tools/orca-smoke-linux.sh) · [Release notes](../../../desktop/RELEASE_NOTES.md#installed-linux-accessibility-a11y-1)

**PERF-1: Budgets for PDF and comics** (P0 · S · after FIX-1)

- [perf-check.sh](../../../desktop/tools/perf-check.sh) gains PDF, CBZ and cold-CBR cases reporting first page and settled memory.
- Use the first measurements to set the limits proposed in section 5.4.
- 20 open-and-close cycles show no retained worker and no cache growth beyond the cap.
- The CI memory limit is recalibrated on GitHub runners.

**Status report.** Local verification passed on Ubuntu 24.04/Xvfb. Median first page was 1,148 ms for the scanned PDF, 834 ms for CBZ and 1,105 ms for cold solid CBR, with settled RSS of 583, 576 and 500 MiB. Across 60 open/turn/close cycles all 21 workers terminated, and cache use levelled off at 25.4 MiB. The 2 GiB pressure test also passed. CI is configured to check the reference memory limits and save raw samples. **Hosted calibration is still open** because the last GitHub Actions run was prevented from starting by an account billing or spending limit. [Measurements and limits](../../../desktop/PERFORMANCE.md)

**LIC-1: Project licence and third-party notices** (P0 · S)

- A licence is chosen and replaces `LicenseRef-proprietary`.
- Packages install a notices file covering UnRAR, PDF.js and its bundled fonts and maps, Readium, the reader fonts (OFL texts are in `web/public/fonts`), and Rust crates.
- A licence scan (for example `cargo deny`) runs in CI.

**Status report.** MIT was selected for Monterrey's own code. Third-party terms are unchanged. Verified the project licence, complete notices and separate UnRAR terms in installed `.deb` and `.rpm` packages and in staged Arch and Flatpak bundles. macOS and Windows packaging includes the same files in configuration but was not built for this check. `cargo deny` and the byte-for-byte notice regeneration check passed locally and are wired into GitHub Actions. The hosted job has not run. [Licence and regeneration instructions](../../../desktop/README.md#licences-and-notices)

**CI-1: Offline four-format smoke and bundle sizes in CI** (P0 · M · after VER-1, PDF-1)

- The `desktop` job builds a `.deb`, installs it in a container with `--network none`, and runs a scripted open, turn, quit and resume for each format.
- [size-check.sh](../../../desktop/tools/size-check.sh) runs against the bundles, not only the binary.
- The job fails if the shipped binary exposes `POST /api/local/dev-log` or `POST /api/local/perf/sample`, which would mean test instrumentation leaked.

**Status report.** The CI job builds both Linux bundles and checks their sizes. The unsigned production `.deb` passed all four open, turn, quit and resume sequences in a clean offline Ubuntu 24.04 container with WebKitGTK 2.52.6. Test routes returned 404 on the production build, and the same gate rejected a deliberately instrumented build. The binary was 12.9 MB and both bundles were 8.9 MB, under the 20 MB cap. A 20,000,001-byte test bundle failed as expected. Hosted verification is still blocked by GitHub Actions billing. [Offline release runner](../../../desktop/tools/release-smoke-linux.sh)

**PKG-1: Fresh packages and the offline install matrix** (P0 · M · after CI-1, DATA-1, CRASH-1)

- `.deb`, `.rpm`, Arch and Flatpak are built from the release commit and installed on clean systems.
- The gate in 1.2 item 1 passes on an X11 and a Wayland session, including launcher icon, dock matching and the Flatpak portal dialog.
- The WebKitGTK version is recorded for each run.

**Status report.** All four packages built from one unsigned candidate snapshot. Clean installs passed offline open, turn, quit and resume for all four formats on X11 and native Wayland. The desktop launchers opened all four formats without taking over the default PDF reader. The Flatpak picker now uses the XDG portal and opened an EPUB outside the sandbox through a document grant. The final release commit, real dock checks and remaining entry-point combinations are still open. [Linux install matrix](../../../desktop/RELEASE_NOTES.md#linux-install-matrix-pkg-1)

**REL-1: Signed release and documentation** (P0 · M · after PKG-1, LIC-1, A11Y-1)

- Tagged version, changelog, SHA-256 checksums and a detached signature for every artifact; `.rpm` signed.
- [README](../../../desktop/README.md), [plan](../../../desktop/plan.md), the project README and AppStream text describe four formats, offline use, password and DRM behaviour, the optional server, current sizes and the revised non-goals.

**Status report.** Updated the release notes, plan, READMEs and AppStream. The signing script verified detached signatures and SHA-256 checksums for all four Linux installers, plus the RPM's embedded signature, using a disposable OpenPGP key. It rejected a tampered package. The GitHub workflow is configured to stop before drafting a release without a production key. No production key is configured, and no official tag, draft or release was created. Hosted CI and the remaining PKG-1 checks are still open. [Release instructions](../../../desktop/README.md#github-desktop-releases)

### 3.3 R2: reader and library depth (P1)

All R2 items depend on REL-1 unless a narrower dependency is listed.

**Reader**

- **RDR-1: Page-first chrome and full key map** (P1 · S).
  - Reader chrome hides while reading and returns on pointer movement or a key. Current idle behaviour was not verified in [ReaderShell.tsx](../../../web/src/reader/ReaderShell.tsx).
  - Add Home, End, go-to-page, and zoom keys for comics and PDF.
  - The shortcuts sheet matches the implementation.
  - **Status report.** Implemented and verified on the installed Linux `.deb` with WebKitGTK 2.52.6 offline. All four formats passed idle fade and reveal without shifting the page. CBZ, CBR and PDF also passed first/last, zoom, invalid-page handling, jump and focus return. The Help sheet lists the page shortcuts. [Installed smoke runner](../../../desktop/tools/release-smoke-linux.sh) (use `--reader-keys`).
- **RDR-2: Bookmarks** (P1 · M).
  - Add, list and jump to bookmarks in all formats, stored in `state.json`.
  - EPUB bookmarks sync if the server accepts them; otherwise they stay local and the UI says so.
  - **Status report.** Implemented. EPUB, CBZ, CBR and PDF can add, jump to and remove bookmarks. The installed Linux `.deb` passed save, restart, jump and removal for all four formats offline. The core tests covered persistence and keeping bookmarks when a local book links to its server record. The server has no bookmark API, so the reader explicitly marks them as local. [Installed smoke runner](../../../desktop/tools/release-smoke-linux.sh) (use `--bookmarks`).
- **RDR-3: Lookup and notes export work in the shell** (P1 · S).
  - Lookup opens the system browser after a one-time notice that the selected word leaves the computer.
  - Markdown export saves through a native Save dialog on each webview.
  - **Status report.** Implemented for EPUB. The installed Linux `.deb` passed lookup cancellation, handoff to the default HTTPS handler, and a keyboard lookup after restart without a second notice. Native Save passed cancellation and wrote the selected UTF-8 Markdown file. Windows and the Flatpak feature compile. Installed macOS, Windows and Flatpak GUI checks remain open. [Installed smoke runner](../../../desktop/tools/release-smoke-linux.sh) (use `--desktop-notes`).

**PDF**

- **PDF-2: Outline and page navigation** (P1 · M).
  - Nested outlines appear in Contents and jump to the right page; without an outline, page numbers are offered.
  - Fixtures: `field-guide.pdf` and `untitled.pdf` from [fixtures.py](../../../desktop/spike/pdf/fixtures.py).
  - From old backlog S6.
  - **Status report.** Implemented. Contents preserves the outline hierarchy, resolves internal destinations and ignores external actions. Documents without a usable outline offer numbered pages. The offline Linux package jumped to the nested chapter in `field-guide.pdf` and to page 3 in `untitled.pdf`. [Installed smoke runner](../../../desktop/tools/release-smoke-linux.sh) (use `--pdf-features`).
- **PDF-3: Text layer, selection, find and accessible text** (P1 · L · after PDF-2).
  - Text PDFs allow selection and copy. Ctrl+F visits matches with predictable focus.
  - A screen reader reads page text.
  - Scans say that searchable text is unavailable.
  - **Status report.** Implemented. Text is selectable in the reader. Ctrl+F searches within the document, marks a chosen match and returns focus to the page. The offline Linux package checked selection, search, the highlighted result and the scan message. Orca 42 spoke PDF body text from **Page text**, and real shortcuts copied it to the system clipboard and pasted it into search. [Installed smoke runner](../../../desktop/tools/release-smoke-linux.sh) (use `--pdf-features`) · [Orca smoke runner](../../../desktop/tools/orca-smoke-linux.sh).
- **PDF-4: Password entry** (P1 · S).
  - A locked PDF prompts for its password, opens with the right one, and re-prompts on the wrong one.
  - The password is never written to disk.
  - Fixture: `locked.pdf`, password `fixture`.
  - **Status report.** Implemented. The offline Linux package passed cancellation, incorrect-password feedback, successful retry and a fresh prompt after restart. The password stays in the PDF.js session and never enters the library profile or API. Locked PDFs do not cache a decrypted cover. [Installed smoke runner](../../../desktop/tools/release-smoke-linux.sh) (use `--pdf-features`).
- **PDF-5: PDF covers** (P1 · S).
  - A bounded first-page render is cached by fingerprint. Today `add_file` returns for PDFs before any cover step.
  - **Status report.** Implemented. The inspector bounds the first-page render to 480 × 640, caches the two library sizes by fingerprint and backfills earlier imports. The offline Linux package loaded both variants before and after restart. Core tests checked backfill, input size validation and reuse when a book is reopened. [Installed smoke runner](../../../desktop/tools/release-smoke-linux.sh) (use `--pdf-features`).

**Comics**

- **CMX-2: CB7 and CBT** (P1 · M · after SEC-2).
  - Both open, list in natural order, and pass the SEC-2 limits.
  - The size cost of each new crate is recorded against the 20 MB cap, and its licence is added to the notices.
  - **Status report.** Implemented. The CB7 decoder accepts stored, LZMA and LZMA2 blocks with a bounded dictionary and directory. CBT reads regular entries from uncompressed TAR without extracting their paths. Core tests covered ordering, the CB7 entry cap, the CBT entry-size cap and page reads. In isolated stripped reader probes, `sevenz-rust2` with `lzma-rust2` added about 226 kB and `tar` with `filetime` about 23 kB. The Linux release build is 13.22 MB unbundled and 9.11 MB as a `.deb`, both under 20 MB. The [third-party notices](../../../desktop/packaging/THIRD_PARTY_NOTICES.txt) include the new dependencies.
- **CMX-3: Image folders and sibling navigation** (P1 · M · after OPEN-2).
  - A folder of images opens as a comic.
  - "Next" and "previous" move between archives in the same folder in natural order, each resuming at its own page.
  - **Status report.** Implemented. Image folders open directly or from **File → Open Image Folder**. Sibling navigation crosses CBZ, CBR, CB7, CBT and image folders in natural filename order. The installed Linux package opened a folder directly, walked from Issue 2 to Issue 10 to Issue 20, and restored each comic’s own place when revisiting it. [Installed smoke runner](../../../desktop/tools/release-smoke-linux.sh) (use `--comic-features`).
- **CMX-4: CBR page sizes** (P1 · S · after CMX-1).
  - Sizes are recorded during extraction, so wide pages show alone in spread layout.
  - **Status report.** Implemented. Page dimensions arrive as the archive extracts, and a completed extraction stores them with the cached pages. Unknown pages stay alone until measured. The installed Linux package rendered the wide CBR page alone, paired the following portraits in RTL order, and restored the spread after restart. [Installed smoke runner](../../../desktop/tools/release-smoke-linux.sh) (use `--comic-features`).
- **CMX-5: Direction, fit and thumbnails** (P1 · M).
  - A per-book reading-direction override exists.
  - Fit-width, fit-height and original-size modes exist.
  - A thumbnail grid exists.
  - Layout, direction, fit and zoom are saved per comic in `state.json`.
  - **Status report.** Implemented. Reading Settings offers direction override, fit width, fit height and original size. The thumbnail grid jumps to a page and returns focus to its button. The installed Linux package exercised the grid and all fit choices, checked the original width of the wide page, and restored layout, direction, fit, zoom and reading position after quitting. [Installed smoke runner](../../../desktop/tools/release-smoke-linux.sh) (use `--comic-features`).
- **CMX-6: Image format handling** (P1 · M · after PERF-1).
  - AVIF and BMP pages are downscaled or bounded in memory. ADR 0005 recorded 574–920 MB for an AVIF comic.
  - Unsupported formats show a per-page message that names the format.
  - **Status report.** Implemented. Desktop AVIF decoding runs one job at a time per reader and downsamples before returning pixels to the page. BMP uses the bounded JPEG variant pipeline. The installed Linux package downscaled synthetic 6.4 MP AVIF and 4.16 MP BMP pages, identified an unsupported TIFF in place, and still opened the next page. [Installed smoke runner](../../../desktop/tools/release-smoke-linux.sh) (use `--comic-features`).

**Library**

- **LIB-2: Folder watching** (P1 · M · after LIB-1). A file added, renamed or removed in a library folder appears within 5 s (proposal). An unmounted drive does not empty the library.
  - **Status report.** Implemented. Desktop checks registered folders every two seconds while open. Core tests cover add, rename, removal, and a disappearing and returning folder without erasing its catalog. The installed Linux smoke picked up a rename and a new file in about one second. [Catalog integration tests](../../../desktop/core/tests/catalog_stories.rs)
- **LIB-3: Metadata and cover overlay** (P1 · L · after DATA-1). Title, authors, series, index, tags and cover can be edited. Edits are stored in app data, survive rescans, and never modify the file.
  - **Status report.** Implemented. The local overlay survives rescans and renames, can be reset, and leaves source bytes unchanged. Tests exercise edited metadata and a replacement cover. [Catalog integration tests](../../../desktop/core/tests/catalog_stories.rs)
- **LIB-4: Catalog filters** (P1 · M · after LIB-3). Filter by format, folder, tag, status and series; searches can be saved. Results return under 200 ms on 5,000 books (proposal).
  - **Status report.** Implemented. Saved searches survive restart. A synthetic 5,000-book catalog returned 834 matches for a combined filter in 43 ms median and 51 ms maximum over 12 warm local requests, including response JSON parsing. [Catalog integration tests](../../../desktop/core/tests/catalog_stories.rs)
- **LIB-5: Remove one book and reveal in file manager** (P1 · S). Remove hides the book and keeps its state. Nothing deletes a user's file without a confirmation that names the path.
  - **Status report.** Implemented. Hiding keeps the source and reading state, including across rescans and restarts. Opening the source explicitly unhides it. Book actions can reveal the source in the file manager. Only a managed download can be deleted, and its full path must be confirmed.
- **BKP-1: Backup and restore** (P1 · M · after DATA-1). Export one archive of library index, reading state, overlay metadata and covers. Import merges with newer-wins and is tested across versions. The server token is never exported.
  - **Status report.** Implemented. Backup exports one versioned ZIP with book references, reading records, metadata overlays, covers and saved searches. Restore accepts versions 1 and 2. Tests cover newer reading progress and deletion records, older ZIP compatibility, and exclusion of the server profile. The installed Linux app passed the native save and open flow. Back up original books separately. [Catalog integration tests](../../../desktop/core/tests/catalog_stories.rs)

**Server**

- **SRV-2: Server PDF** (P1 · M · after SRV-1).
  - Ranged reads go through the authenticated proxy.
  - Downloads go through the PDF importer.
  - Page locators round-trip with the server.
  - [server_sync.rs](../../../desktop/core/tests/server_sync.rs) is extended.
  - From old backlog S7.
  - **Status report.** Implemented. The installed Linux reader rendered an authenticated remote PDF and its indexed local download. The real-server sync test round-tripped PDF page locators, and Go tests rejected unauthenticated, stale, and changed-file ranges. [Installed server smoke](../../../desktop/tools/server-formats-smoke-linux.sh)
- **SRV-3: Download progress and linking** (P1 · S). A progress bar with cancel. Local copies are linked on sign-in once the server's book summary carries `fingerprint`, which needs a server change.
  - **Status report.** Implemented. Transfers show byte counts and can be cancelled without leaving a partial import. The server advertises the fingerprint and size of files it serves as-is. Sign-in links unambiguous matches without writing to the original file. [Server integration tests](../../../desktop/core/tests/server_sync.rs)
- **SRV-4: Cross-device locator check** (P1 · S). A position saved on the iPad opens on the same sentence on the desktop, and back.
  - **Status report.** Implemented and verified in automation. EPUB text anchors round-tripped through a real server with a second device identity. The installed Linux reader saved a text anchor and restored the visible text from a native-style Locator despite a conflicting page progression. The [physical iPad round trip](../../../desktop/README.md#checking-sync-against-a-server) remains open.

**EPUB**

- **EPUB-2: Manifest parity in CI** (P1 · M). The 19-book comparison with the server becomes an automated job against a running server. Open in plan SD1.2.1.
- **EPUB-3: Fidelity reference set** (P1 · M · after EPUB-1). MathML, SVG, Arabic RTL, vertical Japanese and fixed layout are compared with screenshots against the web reader on the oldest and newest supported WebKitGTK. The automated reference fixture passed on 2.50.4 and 2.54.4. [Evidence and remaining scope](../../../desktop/EPUB-FIDELITY.md)

### 3.4 R3: macOS and Windows (P1)

- **MAC-1: Recorded macOS build and smoke** (P1 · M · after REL-1).
  - [macos-package.sh](../../../desktop/tools/macos-package.sh) and [macos-smoke.sh](../../../desktop/tools/macos-smoke.sh) pass on Apple Silicon and Intel.
  - Sizes are recorded.
  - Finder open works when cold and when running.
  - Keychain, menus and VoiceOver are checked.
  - The shipped, non-`pdf-spike` image gets at least launch, `codesign --verify` and `lipo` checks.
- **MAC-2: Developer ID signing and notarization** (P1 · S · after MAC-1; needs a paid account). The `.dmg` is signed, notarized and stapled. Gatekeeper opens it on a clean Mac with no override.
- **WIN-1: Windows installer** (P1 · L · after REL-1).
  - A bundle config and target.
  - A WebView2 presence check with an offline-safe fallback message.
  - A real single instance; today a second start is a second process writing the same JSON files.
  - File associations and Credential Manager.
  - Paths with drive letters and long names.
  - Narrator checked.
  - Under 20 MB.
- **WIN-2: Authenticode signing** (P1 · M · after WIN-1). The installer and binary are signed; SmartScreen behaviour is recorded.
- **UPD-1: Updates** (P1 · M · after MAC-2, WIN-2).
  - Linux updates through the package manager or Flatpak.
  - macOS and Windows use signed update manifests.
  - Checking is opt-in and off until the user enables it, so a fresh install makes no network request.
  - A failed update leaves the old version runnable.
  - Open in plan SD4.3.

### 3.5 R4: interoperability and advanced reading (P2)

- **FMT-1: Plain text, Markdown and HTML** (P2 · M). Opened natively through a generated publication with positions and resume.
- **CNV-1: Comic repackaging** (P2 · M · after CMX-2, CMX-3). Export CBR, CB7, CBT or an image folder as CBZ. RAR is never written.
- **CNV-2: External converter hook** (P2 · M · after FMT-1). If a Calibre `ebook-convert` binary is found, offer "Convert to EPUB and open" for formats in 4.4. Nothing is bundled. Without it, the app explains the option.
- **EDT-1: Metadata write-back** (P2 · L · after LIB-3). Optional write of overlay metadata to an EPUB's OPF or a CBZ's ComicInfo.xml, with a backup copy and a fingerprint relink so reading state follows the changed file.
- **ANN-1: PDF and comic annotations** (P2 · L · after PDF-3, RDR-2). Highlights on PDF text and page notes on comics. `put_highlight` rejects non-EPUB today. Needs a locator format agreed with the server.
- **TTS-1: Read-aloud** (P2 · M). EPUB and text PDFs, using a local system voice only. Feasibility on WebKitGTK is unverified.
- **DICT-1: Offline dictionary** (P2 · M · after RDR-3). User-installed dictionary files; no bundled data.
- **TYPO-1: Typography extras** (P2 · S). User font files, letter and word spacing, paragraph spacing.
- **FTS-1: Cross-library full-text search** (P2 · L · after LIB-4). An index on disk, built in the background, deletable.
- **LIB-6: Store engine** (P2 · L · after DATA-1). Move to SQLite when a 5,000-book library misses the LIB-4 budget or page-turn writes of `state.json` exceed 20 ms (proposal). The plan already anticipates this swap.
- **DEV-1: Send a copy** (P2 · M · after LIB-3). Copy selected books to a folder or mounted device with a naming template.
- **CLI-1: Scriptable commands** (P2 · S · after BKP-1). `--add`, `--list`, `--export-notes` and `--backup`, working without a window.
- **MIG-1: Calibre library import** (P2 · M · after LIB-3). Add a Calibre library folder by reference and read its per-book metadata files into the overlay. The exact layout must be confirmed against the Calibre manual.

### 3.6 R5: broader Calibre workflows (P2)

Keep these workflows in dedicated library, device or publishing views. Use the installed open-and-resume smoke test to catch regressions in the default reader as these features land.

- **META-1: Bulk metadata and cover lookup** (P2 · L · after LIB-3). Preview field and cover changes for a batch, resolve duplicate matches, then apply selected edits to the local overlay. Verify cancellation and partial provider failures.
- **CAT-1: Virtual libraries and portable catalogs** (P2 · M · after LIB-4, FTS-1). Open a named saved filter as a library view and export its title, author, series, format and tag data as CSV or an EPUB catalog.
- **CNV-3: Batch conversion** (P2 · L · after CNV-2). Validate supported DRM-free format pairs against representative fixtures. Save presets, show per-book progress and errors, and reopen successful outputs with contents and metadata intact.
- **EDT-2: Optional EPUB editor and comparison** (P2 · L · after EDT-1). Prototype chapter, stylesheet and contents editing with preview, validation and a before-and-after comparison. Verify that a checkpoint restores a working copy after an invalid edit.
- **DEV-2: MTP interoperability** (P2 · L · after DEV-1). Test discovery and transfer on representative devices per desktop platform. Record the support matrix and confirm that unplugging during transfer preserves existing books.
- **SRV-5: Share and browse an optional library** (P2 · L · after SRV-2, SRV-4). Validate browse, search, open and resume from a second device through authenticated web and OPDS access. Document setup through the optional Monterrey server ([plan §6](../../../desktop/plan.md)).
- **NEWS-1: Scheduled publications** (P2 · L · after CNV-3). Fetch an explicitly subscribed feed, build an EPUB on schedule, and keep a bounded issue history. Evaluate compatibility with user-supplied recipes before enabling custom code.
- **EXT-1: Extensibility** (P2 · L · after CLI-1, META-1). Validate versioned metadata-provider and export extension interfaces. Verify users can inspect permissions, disable an extension and restart after a failed extension update.
- **OCR-1: Searchable scans** (P2 · L · after PDF-3). Evaluate on-device OCR with a multilingual fixture set. Verify that users can cancel indexing, delete the generated text and reopen the original file.

DRM interoperability and AppImage distribution sit outside the parity roadmap. DRM has separate licensing and platform requirements. Linux ships through the package formats in R1, which use the system webview and fit the installer budget.

---

## 4. Reader and format coverage

### 4.1 EPUB

| Capability | Today | Plan |
|---|---|---|
| Reflowable EPUB 2 and 3 | Implemented (Source); Middlemarch checked in app (Recorded) | VER-1, EPUB-3 |
| Fixed layout | Reader support exists but is unreachable for local files | EPUB-1 |
| Contents | EPUB 3 nav, else NCX (`nav_toc`, `ncx_toc`) | — |
| Search | Case-insensitive substring over the reading order, 2–200 characters, re-read per query (`search`) | Latency budget in PERF-1 |
| MathML, SVG, RTL, vertical | Depends on the webview; Needs installed-app test | EPUB-3 |
| Scripted content and remote resources | Author scripts are disabled and the desktop frame allows only book assets and reader fonts. Verified on the Linux smoke package. | VER-1, MAC-1, WIN-1 |
| Embedded audio and video | MIME types served; playback untested | VER-1 |

### 4.2 PDF

| Capability | Today | Plan |
|---|---|---|
| Text PDFs | Canvas with selectable text and in-book search | PDF-3 |
| Scans (JPEG 2000, JBIG2) | Decoders bundled; JPEG 2000 rendered offline (Recorded) | PERF-1 for large scans |
| Accessibility | **Page text** offers a keyboard-accessible transcript. Scans announce that text is unavailable | PDF-3 |
| Outline | Nested Contents, with a numbered page list fallback | PDF-2 |
| Search | Ctrl+F finds and highlights matches in PDF text | PDF-3 |
| Password | Prompts on open without storing the password | PDF-4 |
| Rotation and mixed page sizes | Geometry indexed per page; rotation checked (Recorded) | — |
| Forms, XFA, scripts | XFA disabled; no script sandbox; no form layer found | Stay read-only; document it |
| Covers | Bounded first-page cover cached by fingerprint for unlocked PDFs | PDF-5 |
| Changed or missing file | 409, 404 and 422 with messages; the reader polls every 3 s (`verifyFile`) | — |

### 4.3 Comics

| Capability | Today | Plan |
|---|---|---|
| Archives | CBZ (deflate), CBR through UnRAR, CB7 and uncompressed CBT | CMX-2 |
| Archive edge cases | RAR5, multi-volume, encrypted archives and other zip methods are unverified (zip is built with `deflate` only) | Fixtures in FIX-1; clear errors |
| Image formats | JPEG, PNG, WebP, GIF, AVIF and BMP. Unsupported TIFF, JPEG XL and HEIC are named on their pages | CMX-6 |
| Spreads | Auto, single and two-page. Wide pages stay alone, including in extract-on-demand archives | CMX-4 |
| Manga direction | ComicInfo default with a per-book left-to-right or right-to-left override | CMX-5 |
| Zoom and pan | Fit modes and 1–4× zoom with keyboard, wheel or pinch. Layout, direction, fit and zoom persist per comic | RDR-1, CMX-5 |
| Thumbnails | Seek preview and a paged thumbnail grid | CMX-5 |
| Folder navigation | Direct image-folder reading and previous/next comics in natural order | CMX-3 |
| Vertical scroll | Implemented | VER-1 |

### 4.4 Compatibility plan for additional DRM-free formats

| Class | Formats | Milestone |
|---|---|---|
| **Native today** | EPUB 2 and 3 (including fixed layout), PDF, CBZ, CBR, CB7, CBT and image folders | R1, R2 |
| **Native, planned** | TXT, Markdown and HTML | R4 |
| **By conversion, external tool** | MOBI, AZW3, FB2, DOCX, RTF, ODT and similar, DRM-free only. Confirm the list against the Calibre manual's conversion chapter | R4: CNV-2 |
| **Unsupported, with a clear message** | DRM-protected files of any kind, audiobooks, DjVu, CHM, LIT | — |

### 4.5 Cross-cutting reader features

| Feature | Today | Plan |
|---|---|---|
| Reading position | Per book, newest write wins. EPUB uses Readium Locators; PDF and comics use page locators ([pdfLocator.ts](../../../web/src/reader/pdfLocator.ts), [comicPages.ts](../../../web/src/reader/comicPages.ts)). A newer position from another device prompts to continue | DATA-1 durability; SRV-4 |
| Annotations | EPUB highlights in four colours with notes up to 16,000 bytes; none for PDF or comics | RDR-2, ANN-1 |
| Export | EPUB notes as Markdown through a native Save dialog | RDR-3; all-books export in BKP-1 |
| Typography | Four bundled fonts plus publisher's, text size, line height 1.2–2.2, three margins, justify, hyphens, publisher styles, paged or scroll, five page themes, warmth ([readingDefaults.ts](../../../web/src/reader/readingDefaults.ts)) | TYPO-1 |
| Dictionary | EPUB selection lookup in the default browser after a first-use notice | RDR-3, DICT-1 |
| Read-aloud | None found in `web/src` | TTS-1 |
| Accessibility | Reduced motion and GNOME high contrast (Recorded); labelled controls and live regions (Source); no screen-reader run | A11Y-1, PDF-3, MAC-1, WIN-1 |
| Keyboard | Arrows (RTL-aware), Space, Page Up/Down, T, A, F, Esc, plus menu accelerators | RDR-1 |

---

## 5. Release gates

"Entry point" is where the gate is checked today, or where to add it. Numeric targets not yet measured are marked **Proposal**.

### 5.1 Distribution

| Gate | Requirement | Entry point | Milestone |
|---|---|---|---|
| Linux signing | Checksums and detached signatures for every artifact; `.rpm` signed | New release step after [linux-packages.sh](../../../desktop/tools/linux-packages.sh) and [flatpak.sh](../../../desktop/tools/flatpak.sh) | R1 |
| macOS signing | Developer ID, notarized, stapled; `codesign --verify --deep --strict` and Gatekeeper pass | [macos-package.sh](../../../desktop/tools/macos-package.sh), [macos-smoke.sh](../../../desktop/tools/macos-smoke.sh) | R3 |
| Windows signing | Authenticode on installer and binary | New | R3 |
| Updates | None in R1 beyond package managers; opt-in signed updates later | New (UPD-1) | R3 |
| Size | Binary and every bundle ≤ 20 MB | [size-check.sh](../../../desktop/tools/size-check.sh), checks both native bundles in CI-1 | R1 |
| Licences | Project licence stated; notices shipped; licence scan clean | CI licence and notices check (LIC-1) | R1 |

### 5.2 Platform and install

| Gate | Requirement | Entry point | Milestone |
|---|---|---|---|
| OS support | Ubuntu 22.04 and 24.04, Debian 12, Fedora 42, Arch, Flatpak (GNOME 51), each on X11 and Wayland | [PKG-1 headless install matrix](../../../desktop/RELEASE_NOTES.md#linux-install-matrix-pkg-1); real dock checks still open | R1 |
| Webview | Minimum tested WebKitGTK: 2.50.4. The smoke log reports the version it used | CI-1 smoke and PKG-1 matrix | R1 |
| macOS and Windows | macOS 15.0 or later, universal; Windows 10 and 11 with WebView2 | MAC-1, WIN-1 | R3 |
| Offline first run | Fresh profile, `--network none`: open, read, quit and resume in all four formats; no request leaves the machine | [run-linux.sh](../../../desktop/spike/pdf/run-linux.sh) pattern, extended in CI-1 | R1 |
| File associations | EPUB, PDF, CBZ, CBR open from a file manager, cold and running; Monterrey does not become the default PDF app | PDF-1, PKG-1 | R1 |
| Installed-app smoke | Scripted open, turn, quit and resume from the installed package, not from `cargo run` | CI-1 on Linux; [macos-smoke.sh](../../../desktop/tools/macos-smoke.sh) on macOS | R1, R3 |

### 5.3 Data, privacy and safety

| Gate | Requirement | Entry point | Milestone |
|---|---|---|---|
| Persistence and migrations | Schema versions; a 0.1.0 profile upgrades intact; a newer profile is refused, not overwritten | New tests in `core/tests` (DATA-1) | R1 |
| Crash and data recovery | Kill during a write, a full disk, a corrupt file and a crash loop each end in a usable app with the last good state | DATA-1, CRASH-1 tests | R1 |
| Local privacy | Local reading starts and runs without telemetry or network requests. Verify when mDNS starts in [discovery.rs](../../../desktop/core/src/discovery.rs). Server credentials stay in the keychain | Network-namespace check in CI-1 | R1 |
| Online lookup | Ask before the first use that sends selected text to a lookup provider | RDR-3 | R2 |
| Untrusted publications | SEC-1 and SEC-2 fixtures pass; no panic on any corrupt fixture | `cargo test -p monterrey-core`; CI-1 smoke | R1 |
| Shipped features | No `perf` or `pdf-spike` code in release artifacts | CI-1 probe of `/api/local/dev-log` | R1 |

### 5.4 Quality

| Gate | Requirement | Entry point | Milestone |
|---|---|---|---|
| Performance, EPUB | Resume ≤ 1,000 ms, ≥ 55 fps, ≤ 600 MiB settled RSS on Ubuntu 24.04/Xvfb | [Performance checks](../../../desktop/PERFORMANCE.md). CI reports timing and enforces memory. Hosted calibration pending. | R1 |
| Performance, PDF | First painted page ≤ 1,400 ms and ≤ 720 MiB settled RSS for the 53 MB scan | PERF-1 reference limits | R1 |
| Performance, comics | CBZ ≤ 1,100 ms and ≤ 700 MiB. Cold solid CBR ≤ 2 s and ≤ 625 MiB. | PERF-1 reference limits | R1 |
| Performance, repeated opens | 20 rounds per paged format. No live PDF worker after close, cache ≤ 2 GiB, after-close RSS ≤ 1,050 MiB and warm median drift ≤ 64 MiB. | PERF-1 reference limits | R1 |
| Performance, library | **Proposal:** 5,000 books listed ≤ 200 ms; rescan of an unchanged folder ≤ 1 s. Recorded: 36 ms rescan for 55 books | New case in perf-check | R2 |
| Fixture coverage | Every format, every error class and the security fixtures are in-repo; tests fail when a fixture is missing | FIX-1; `cargo test`; the web `npm test` | R1 |
| Accessibility | Keyboard-only and Orca pass recorded; VoiceOver and Narrator on their platforms | A11Y-1, MAC-1, WIN-1 | R1, R3 |
| Server compatibility | [server_sync.rs](../../../desktop/core/tests/server_sync.rs) passes against a current server; manifest parity automated | EPUB-2, manual until then | R2 |

---

## Appendix: carried over from backlog.md

| Old item | Status in this backlog |
|---|---|
| S1 PDF rendering and byte delivery | Done (Recorded). Not repeated. |
| S2 Import, read and resume local PDFs | Done (Source and Recorded). Not repeated. |
| S3 Local opening as first run | Format lists are done in source. The rest is OPEN-1, OPEN-2, DATA-1, CRASH-1. |
| S4 EPUB and comic regressions | VER-1, EPUB-1, CMX-1, FIX-1, SRV-1. Server-only PDFs are listed but cannot be read or downloaded in the desktop app. |
| S5 Package and verify | PDF-1, PKG-1, CI-1, PERF-1, A11Y-1, REL-1. |
| S6 PDF navigation and text | PDF-2, PDF-3, PDF-4, PDF-5. |
| S7 Server PDF | SRV-2. |
| S8 macOS and Windows installers | MAC-1, MAC-2, WIN-1, WIN-2. |
| Open items in plan.md (watching, cache limit, download progress, iPad round trip, manifest test in CI, updates) | LIB-2, DATA-2, SRV-3, SRV-4, EPUB-2, UPD-1. |
