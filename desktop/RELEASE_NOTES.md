# Monterrey Desktop 0.1.0

## Installed Linux regression (VER-1)

These tests used unsigned x86_64 packages from the candidate working tree on 2026-12-04. The packages were built with `pdf-spike` so the smoke probes could observe the reader. Each run installed the package in a fresh container, used disposable profiles and synthetic publications, and ran with networking disabled. This is not the signed release or the X11/Wayland desktop matrix in PKG-1.

| Artifact | Test environment | Reader | Native shell and file entry points |
|---|---|---|---|
| `Monterrey_0.1.0_amd64.deb` | Ubuntu 22.04, WebKitGTK 2.50.4, X11/Xvfb | EPUB, CBZ, solid CBR and PDF passed | Native menus and accelerators, drag and drop, and Thunar PDF Open With passed |
| `Monterrey-0.1.0-1.x86_64.rpm` | Fedora 42, WebKitGTK 2.52.3, X11/Xvfb | EPUB, CBZ, solid CBR and PDF passed | Native menus and accelerators, drag and drop, and Thunar PDF Open With passed |
| Arch package | Not built from this working tree | Not run | Pending under PKG-1 |
| Flatpak | Not built from this working tree | Not run | Pending under PKG-1 |

### What passed

- **EPUB.** Bundled fonts, styles and images rendered without a network. Publication scripts and remote resources stayed blocked. The keyboard opened Contents, changed chapter, and typed and selected an in-book search result. Text sizing changed on the rendered page. Contents and Reading settings returned focus on Escape. After restart, the reader restored the search position, the highlight, and its edited note.
- **Comics.** Nested pages sorted naturally with `2` before `10`. The explicit ComicInfo cover rendered, spreads followed right-to-left order, and vertical scrolling updated the page indicator. JPEG (`.jpg` and `.jpeg`), PNG, GIF, WebP, AVIF and BMP decoded on screen. The solid RAR rendered with a cold cache. After restart it resumed on page two from the warm cache, even after the disposable source copy was made unreadable to UnRAR.
- **PDF.** The installed reader smoke passed import, invalid-file handling, rotation, layouts, zoom, saving and restoring the active window and page, and removal recovery.
- **Native shell.** The probe clicked all 17 native Linux menu actions and pressed all 15 distinct accelerators. It verified the effects, including Ctrl+W closing the focused second window and leaving the first open.
- **File entry points.** An X11 file drop reached the running app. Thunar opened one PDF on a cold launch and a second PDF in the already running app. The existing default PDF viewer stayed selected.

The `.deb` also passed fixed-layout EPUB open and resume for both supported metadata variants, plus CBR cancellation, interruption recovery and corrupt-cache repair. All 13 Rust fixture tests and 77 web tests passed.

### Reproduce

Build the web assets with `npm --prefix web run build -- --mode pdf-spike`, then build the packages from `desktop` with `cargo tauri build --ci --bundles deb,rpm --features pdf-spike --config '{"build":{"beforeBuildCommand":""}}'`. Use either resulting probe package as the first argument to each runner. The shell runner uses a real GTK menu and physical X11 clicks and keys.

- [EPUB and comics reader](tools/installed-reader-smoke-linux.sh)
- [Publication isolation and PDF reader](spike/pdf/run-linux.sh), using `publication` and `reader`
- [Native menus and accelerators](tools/installed-shell-smoke-linux.sh)
- [Open, picker and drag and drop](tools/open-smoke-linux.sh)
- [Thunar Open With](tools/pdf-open-with-smoke-linux.sh)

The bundled [AVIF decoder notices](../web/public/assets/licenses/avif/README.txt) cover the offline fallback used when a system webview cannot decode an AVIF page.

## Installed Linux accessibility (A11Y-1)

The Ubuntu 22.04 x86_64 `.deb` was tested offline under X11/Xvfb with WebKitGTK 2.50.4, Orca 42, and Speech Dispatcher with eSpeak NG. The test sent real keyboard input and checked Orca's generated speech, not just the page's accessibility labels.

- Library and book-detail reading links were spoken and operable. Contents, book search, Notes and Reading settings opened from the keyboard. Escape returned focus, and the narrow settings dialog and wide sidebar both worked. The focused theme option retained its two-tone ring in Paper, Sepia, Dusk and Night.
- Selecting an EPUB paragraph, adding a note, and finding the saved note worked with Orca. A separate keyboard run selected a custom text range with Shift+End. Comic page controls were spoken and navigable.
- After a damaged PDF was opened, Orca read the reason and the recovery controls. Keyboard retry opened the repaired copy. Zoom and panning worked from the keyboard, and Orca spoke the last-page notice when its action received focus.

All 80 web tests, 14 Rust fixture and open-report tests, and the installed reader, PDF, publication isolation and open-flow smokes passed. This pass does not include PDF body text, macOS VoiceOver, or Windows Narrator. [Installed Orca smoke test](tools/orca-smoke-linux.sh)

## Production package smoke (CI-1)

The unsigned production `.deb` passed the reader check in an offline Ubuntu 24.04 container under X11/Xvfb, with WebKitGTK 2.52.6. The reader rendered EPUB, CBZ, solid CBR and PDF, advanced to the second page or chapter, quit normally, and reopened at the saved position. The release package returned 404 for both test endpoints. The guard rejected a separate deliberately instrumented build. The binary was 12.9 MB and both Linux installers were 8.9 MB. [Release package runner](tools/release-smoke-linux.sh)

## Linux install matrix (PKG-1)

The x86_64 packages came from the same isolated candidate commit (`82602bba55760326f0c6070e6eb007b1194b2006`). It was not tagged, pushed or published. Each package was installed with its own package manager on a clean Linux runtime. The sessions had only a loopback interface. The reader opened, rendered, advanced, quit and resumed synthetic EPUB, CBZ, solid CBR and PDF in both a real X11 server (Xvfb) and a native Wayland compositor (headless labwc).

| Package | Clean runtime | WebKitGTK | X11 | Wayland |
|---|---|---|---|---|
| `.deb` | Ubuntu 22.04 | 2.50.4 | Passed | Passed |
| `.deb` | Debian 12 | 2.50.6 | Passed | Passed |
| `.deb` | Ubuntu 24.04 | 2.52.6 | Passed | Passed |
| `.rpm` | Fedora 42 | 2.52.3 | Passed | Passed |
| Arch package | Arch Linux | 2.54.4 | Passed | Passed |
| Flatpak | GNOME Platform 51 on Fedora 42 | 2.54.4 | Passed | Passed |

The launcher entries and installed icons matched the observed X11 window class and Wayland app ID. Launching each of the four formats through all four installed desktop entries worked and preserved an existing default PDF viewer. Flatpak initially failed to open the picker inside its GTK sandbox. The package now uses XDG FileChooser explicitly. The rebuilt Flatpak opened an EPUB outside its permitted paths through a document-portal grant, rendered it, and saved page two.

The headless sessions do not cover a graphical dock, and the repeated reader check is not an exhaustive test of every file entry point on every desktop. The final release commit and signed artifacts still need their release pass.

## Signing rehearsal (REL-1)

An offline rehearsal signed copies of the four Linux packages with a disposable OpenPGP key. The detached signatures, signed checksum list and embedded RPM signature verified. Checksums detected a later change to the Flatpak copy. The tested unsigned inputs were unchanged. This key and these signatures are not release credentials. No tag or download was published. [Signing and verification instructions](README.md#github-desktop-releases)
