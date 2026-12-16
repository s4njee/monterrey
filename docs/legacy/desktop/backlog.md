# Monterrey Desktop backlog

> **Archived 15 December 2026.** Kept for its history and evidence. Open work moved to the
> single [backlog.md](../../../backlog.md), which cites these story ids. Links were updated for the move; the
> text is otherwise unchanged.

Ship an installable desktop app that opens and resumes local EPUB, PDF, CBZ, and CBR files. A fresh install can browse a local library and read with the network disabled, without an account or a running Monterrey server. Keep the existing Tauri shell, Rust local API, and shared web reader. Ship Linux first, then macOS and Windows, following the [desktop plan](../../../desktop/plan.md) and [toolkit decision](../../adr/0005-desktop-toolkit.md).

P0 is the Linux release gate. P1 follows the first release. An S estimate is under a day, M is a few days, and L is a week or more. The four-format release scope includes PDF, an explicit change to the original desktop plan.

## Where the project stands

| Area | Implemented | Release gap |
|---|---|---|
| Local desktop | File picker, drag and drop, CLI, second-launch forwarding, folder scan, local reading state, and window restore. [Tauri shell](../../../desktop/app/src/main.rs) · [Local store](../../../desktop/core/src/store.rs) | Verify the installed, offline flow for all four formats. Show cold-launch errors in the window, where users opening files from a file manager can see them. |
| EPUB | Rust publication manifests and resources, with the shared Readium reader for navigation, typography, search, highlights, and notes. [EPUB core](../../../desktop/core/src/epub.rs) · [EPUB reader](../../../web/src/reader/EpubReader.tsx) | Exercise local EPUB features and previous reading state in the packaged app. |
| CBZ and CBR | ZIP and RAR readers, natural page order, ComicInfo metadata, scaled pages, and a cache for solid RAR. The desktop API currently presents both formats as `cbz`. [Comic core](../../../desktop/core/src/comic.rs) · [Format model](../../../desktop/core/src/model.rs) | Cover both file types in release tests, including cold-cache CBR reads and extraction failures. |
| PDF | Desktop imports and indexes local PDFs with the bundled PDF.js worker. It renders through a bounded local byte source and resumes using the saved page locator. [PDF reader](../../../web/src/reader/pdfBook.tsx) · [Desktop API](../../../desktop/core/src/api.rs) | Add file associations, then extend PDF navigation, text, and optional server support. |
| Distribution | Linux `.deb`, `.rpm`, Arch, and Flatpak recipes exist. macOS has a universal disk image for local testing with associations for all four formats. [Desktop README](../../../desktop/README.md) · [Packaging plan](../../../desktop/plan.md#d4--packaging-and-release) | Verify the Linux file associations and offline install matrix, sign and notarize the macOS release, and build the Windows installer. |

## P0 — Linux standalone release

### S1 — Prove PDF rendering and byte delivery (M)

- [x] Rendered the guide, a JPEG 2000 scan, and a 53.1 MB PDF in an offline release `.deb` on Ubuntu 22.04 with WebKitGTK 2.50.4. Verified the worker, WASM, CMap, font, and ICC payloads, and fixed missing static assets to return 404. [Packaged Linux results](../../../desktop/spike/pdf/README.md#packaged-linux-check)
- [x] Chose PDF.js’s explicit range transport over the app scheme, with reads keyed by book ID and capped at 1 MiB. The large fixture read 2.8 MB for the first page and 3.8 MB total to reach the last. Verified invalid ranges and cancellation. The standard `.deb` and binary fit the 20 MB cap. [Transport measurements](../../../desktop/spike/pdf/README.md#packaged-linux-check)
- [x] Chose the bundled PDF.js worker for page count, geometry, rotation, title, and outline. A three-document batch kept the event loop responsive and read 1.7 MB to inspect the large file, compared with 53.1 MB for the tested Rust parser. S2 will connect the inspector to folder registration and cache its results. [Metadata comparison](../../../desktop/spike/pdf/README.md#rust-metadata-comparison)

### S2 — Import, read, and resume local PDFs (L · after S1)

- [x] Local import recognizes `.pdf` case-insensitively on direct open and folder scan. The worker stores page count, effective dimensions, and the embedded title, with filename and cover-placeholder fallbacks. Reopens and rescans keep the same identity, and EPUB and comic entries survive reload. [Format model](../../../desktop/core/src/model.rs) · [Local store](../../../desktop/core/src/store.rs)
- [x] The local API serves `format: pdf`, a geometry manifest, and revision-checked reads of up to 1 MiB. Comic image routes remain archive-only. The shared reader uses its PDF controls and saves a page locator that the desktop restores on relaunch. [Desktop API](../../../desktop/core/src/api.rs) · [PDF locator](../../../web/src/reader/pdfLocator.ts)
- [x] Missing, corrupt, empty, and locked files give actionable errors. A batch can finish indexing its valid PDFs after failures. The reader detects changed or removed sources, including cached PDFs, and offers a link back to the library. The PDF worker and its assets load locally. [PDF byte source](../../../desktop/core/src/pdf.rs) · [Offline smoke test](../../../desktop/spike/pdf/README.md#local-reader-smoke-test)
- [x] The sample-library test distinguishes PDF from comic image routes. The Rust integration test covers bounded reads, stale bytes, retries, deduplication, and persisted locators. An Ubuntu 22.04 release package passed the offline reader smoke test with the text and scanned fixtures, a rotation check, rejected files, and a second launch at the saved page. [Sample-library test](../../../desktop/core/tests/sample_library.rs) · [PDF API test](../../../desktop/core/tests/local_pdf.rs) · [Offline smoke test](../../../desktop/spike/pdf/README.md#local-reader-smoke-test)

### S3 — Make local opening the first-run experience (M · PDF checks after S2)

- [ ] Update the native picker, welcome screen, and unsupported-file messages to list all four formats. Check File → Open, `Ctrl+O`, drag and drop, CLI, and file-manager Open With on both a cold launch and an already running instance. Test Unicode names, paths with spaces, and mixed valid and invalid selections. Keep the existing first-success behavior for a multi-file open and make all other successes and failures visible from the library. [Shell](../../../desktop/app/src/main.rs) · [Desktop controls](../../../web/src/components/DesktopActions.tsx)
- [ ] Make the offline and recovery states read like a local app. Fresh install opens to Open File and Add Folder. Missing files, unmounted folders, and stale restored windows keep a route back to the library and a way to retry or reopen the file. A disconnected or expired optional server account leaves local actions available. Verify that a fresh local profile starts, reads, and saves with the network disabled and a local session starts without a working keyring. [Routes](../../../web/src/App.tsx) · [Window restore](../../../desktop/app/src/windows.rs)
- [ ] Verify reading position, settings, EPUB highlights and notes, and library state survive restart and upgrade. Retain the existing fingerprint-based relocation behavior when a file is moved and reopened. Check two windows open on the same title, a read-only source folder, and a failed app-data write. Surface persistence failures while retaining the last valid saved data. [Local store](../../../desktop/core/src/store.rs) · [Reading progress](../../../web/src/reader/progress.ts)

### S4 — Verify EPUB and comic regressions (M · can start alongside S1)

- [ ] Check reflowable and fixed-layout EPUBs with bundled fonts and images, chapter navigation, text search, typography changes, and highlight/note restore in the system webview. Exercise keyboard-only navigation and focus return from panels. Check that ordinary reading works offline even when a book references a remote resource. [EPUB reader](../../../web/src/reader/EpubReader.tsx)
- [ ] Exercise CBZ and CBR with nested paths, `2` before `10`, ComicInfo covers, right-to-left spreads, vertical scrolling, and supported image formats on the shipping webview. Check a solid RAR at cold and warm cache, a bad entry, and cancellation or retry after an interrupted extraction. Assert a bounded wait, an actionable page error, and recovery from an incomplete cache. Add a small local CBR fixture to the desktop test path. [Comic core](../../../desktop/core/src/comic.rs) · [Paged reader](../../../web/src/reader/ComicReader.tsx)
- [ ] Smoke-test existing opt-in server use for EPUB and comics when touching shared routes. The desktop currently maps remote non-EPUB books to `Cbz`. Handle remote PDFs explicitly and keep them out of the comic rendering path. Full PDF streaming, downloads, and sync are tracked in S7. [Remote book mapping](../../../desktop/core/src/server.rs)

### S5 — Package and verify the four-format install (M · after S2–S4)

- [ ] Add PDF to Tauri file associations, the Linux desktop entry, and AppStream metadata. Register all four types as available viewers. Verify file-manager selection, launch from the dock or app menu, and the Flatpak file dialog on real Linux desktops. Continue shipping the UnRAR license and include notices for any new bundled components. [Tauri config](../../../desktop/app/tauri.conf.json) · [Desktop entry](../../../desktop/packaging/linux/monterrey.desktop) · [AppStream metadata](../../../desktop/packaging/linux/dev.monterrey.Monterrey.metainfo.xml)
- [ ] Build fresh `.deb`, `.rpm`, Arch, and Flatpak artifacts. Install each in a clean supported environment. With networking disabled at run time and a fresh app profile, use the installed app to open one file of each format, turn or jump pages, quit, reopen, and confirm the saved location. Exercise both an X11 and a Wayland session across the Linux matrix. Do a manual keyboard and screen-reader pass on controls, dialogs, and error recovery.
- [ ] Extend the existing Desktop CI job with a four-format offline webview smoke run. Use `make desktop-test`, `make web-test`, `make desktop-size`, and `make desktop-perf` to catch regressions. Keep the existing 20 MB binary and per-installer cap and the EPUB performance baseline. Record first-page time and settled memory for representative PDF, CBZ, and CBR fixtures, including a large scan and a solid archive. Set platform-appropriate limits using those measurements and check repeated open/close cycles for retained workers and memory or cache growth. [Desktop CI job](../../../.github/workflows/ci.yml)
- [ ] Update the desktop README, desktop plan, and project README together. Document the four file types, offline opening and resume, supported Linux packages, password/DRM behavior, and the optional server connection. Make the installable artifacts ready to release once the offline matrix passes. [Desktop README](../../../desktop/README.md) · [Desktop plan](../../../desktop/plan.md) · [Project README](../../../README.md)

## P1 — Reader depth and platform coverage

### S6 — PDF navigation and text (M · after S2)

- [ ] Show nested PDF outlines in Contents and map internal destinations to page jumps. Generate first-page covers at bounded size and cache by file fingerprint. Offer page numbers when an outline is absent. Use the existing `field-guide.pdf` outline and the outline-free `untitled.pdf` as acceptance fixtures.
- [ ] Add selectable text, in-document Find, and accessible text where a PDF exposes a text layer. Keyboard Find visits matches and moves focus predictably. Scans retain page navigation and report when searchable text is unavailable. Track OCR, annotations, forms, and password entry as follow-ups after the basic reader is stable.

### S7 — Optional server PDF support (M · after S2)

- [ ] Map remote `pdf` records to the PDF reader, carry partial file reads through the authenticated proxy, and route downloads through the local PDF importer. Check that a downloaded PDF opens offline, local and remote IDs resolve to the same book after linking, and page locators round-trip with the server. Extend the existing sync test. Local operation stays usable through sign-in, expired credentials, and sign-out. [Server sync test](../../../desktop/core/tests/server_sync.rs)

### S8 — macOS and Windows installers (L · after Linux release)

- [x] Build a universal macOS `.dmg` for local testing. The disk image is under 20 MB. The packaged WKWebView rendered EPUB, PDF, CBZ, and CBR through Launch Services on macOS 26.6.2. The smoke tests include a Unicode path, PDF byte ranges, and page restore under Rosetta. [macOS package](../../../desktop/README.md#macos-package)
- [ ] Sign the macOS release with Developer ID and notarize it. Run the install, file picker, drag-and-drop, and VoiceOver checks, including on the declared minimum macOS version. Check why the warm EPUB fixture rendered without updating its last-opened timestamp. [Desktop packaging plan](../../../desktop/plan.md#d4--packaging-and-release)
- [ ] Build and verify a signed Windows `.msi` with WebView2. Run the four-format offline matrix, including Explorer file launches, window restore, PDF byte ranges, and Narrator. Check the installer size. [Desktop packaging plan](../../../desktop/plan.md#d4--packaging-and-release)
  - The x64 executable rendered EPUB, text and scanned PDFs, CBZ, and CBR in WebView2 on the Windows 11 VM. CLI opens from a folder with spaces and Unicode reused one running process. A scanned PDF reopened at page 2 after a normal quit. The MSI recipe and file associations are in place but still need native install testing. [Windows preview and VM checklist](../../../desktop/README.md#windows-preview)

## Suggested order

Start S1 and S4 together. Use the PDF transport and metadata result to start S2, then verify the combined local opening and recovery flows in S3. S5 is the release gate. S6, S7, and S8 can proceed independently once their dependencies are met.
