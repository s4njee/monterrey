# Monterrey Desktop

A small EPUB and comic (CBZ, CBR) reader for Linux, then macOS and Windows: the web reader
(`web/`) in the system webview, with a Rust core that reads books from your disk. See
[plan.md](plan.md) for goals and milestones, and [ADR 0005](../docs/adr/0005-desktop-toolkit.md)
for why it's Tauri.

**Size budget: 20 MB** for the binary and every installer bundle (`make desktop-size`).
With D2 (server sign-in and sync) the binary is 9.9 MB and the `.deb` and `.rpm` are 6.1 MB.

## Layout

| Folder | What it is |
|---|---|
| `core/` | `monterrey-core`: the library (EPUB, CBZ, CBR), local state, the local API, and the server client and sync (`server.rs`, `remote.rs`, `discovery.rs`) |
| `app/` | `monterrey-desktop`: the Tauri shell (`monterrey://` protocol, dialogs, drag and drop, the keychain, the menu bar, windows and their state, single instance) |
| `tools/size-check.sh` | Fails if the binary or a bundle is over budget |
| `tools/perf-check.sh` | Measures start-up, page turns and memory against the D3 budgets |
| `spike/` | The D0 prototypes (Tauri and gpui), kept for reference |

The web app runs **unchanged**. The core answers the same `/api/...` requests as the Go server,
with the same response shapes (`server/internal/httpapi`), over `monterrey://localhost`. The few
desktop differences in `web/` are in `src/platform.ts` and `src/components/DesktopActions.tsx`.
Desktop-only endpoints are under `/api/local/`:

| Endpoint | Does |
|---|---|
| `POST /api/local/pick-files` | Native Open dialog; adds and returns `{ids, failed}` (app) |
| `POST /api/local/pick-folder` | Native folder dialog; adds the folder and scans it (app) |
| `GET /api/local` | Library folders and counts |
| `POST /api/local/files` `{paths}` | Adds files by path |
| `POST /api/local/folders` `{path}` | Adds a folder and scans it |
| `DELETE /api/local/folders?path=` | Removes a folder's books from the library (state is kept) |
| `POST /api/local/rescan` | Rescans every folder |
| `GET /api/local/server` | Server account, connection state, last sync, changes waiting |
| `GET /api/local/server/discover` | Servers found on the network (mDNS) |
| `POST /api/local/server/sign-in` `{address, name?, username, password}` | Signs in with the device flow; the token goes to the keychain |
| `POST /api/local/server/sign-out` | Revokes the token and forgets the server's books (downloads stay) |
| `POST /api/local/server/sync` | Syncs now |
| `POST /api/local/server/downloads` `{id}` | Downloads a server book and links it to the server's id |
| `DELETE /api/local/server/downloads/{id}` | Deletes a downloaded copy |

Data lives in the app data folder (`~/.local/share/dev.monterrey.desktop/` on Linux):
`library.json`, `state.json`, `covers/`, and for a server `server.json` (account without the
token, the server's book list, the sync queue) and `downloads/`. The token is in the system
keychain (Secret Service on Linux, so GNOME Keyring or KWallet). Extracted CBR pages and scaled comic pages are in the
cache folder (`~/.cache/dev.monterrey.desktop/`).

## Build and run

Needs Rust (stable), Node (for `web/`), and WebKitGTK 4.1 on Linux (`webkit2gtk-4.1` on Arch).

```bash
make desktop-run ARGS=path/to/book.epub
```

```bash
make desktop-test
```

```bash
make desktop-bundle
```

```bash
make desktop-size
```

`make desktop-run` builds `web/dist` first, because the app embeds it at compile time. With no
arguments it reopens the windows that were open at the last quit (or the library). Files and
folders on the command line are added and the first book opens; if the app is already running,
it opens them instead. Window sizes, the zoom level and the open windows are kept in
`windows.json` in the data folder.

Help ▸ Keyboard Shortcuts (Ctrl+/) lists the shortcuts. On KDE the app turns off the global-menu
GTK module for itself (it crashes muda's menu bar), so the menu bar is in the window.

### Performance budgets

```bash
make desktop-perf
```

Builds a measuring release binary in `target/perf`, then reports start-up to the last-read page,
frames per second while turning pages, and memory at rest, failing if one is over budget
(`PERF_FIRST_PAGE_MS`, `PERF_MIN_FPS` and `PERF_MEMORY_MB` change the budgets).

### Checking the app by hand, scripted

Debug builds run the JavaScript file named by `MONTERREY_DEV_SCRIPT` in the page, and accept
`POST /api/local/dev-log` (printed to the terminal). Point `XDG_DATA_HOME` and `XDG_CACHE_HOME`
at a scratch folder to keep your own library out of it:

```bash
XDG_DATA_HOME=/tmp/m/data XDG_CACHE_HOME=/tmp/m/cache MONTERREY_DEV_SCRIPT=turn.js cargo run -p monterrey-desktop -- book.epub
```

### Checking sync against a server

`core/tests/server_sync.rs` signs in to a real server as this computer and as a second device,
and checks reading through the server, sync both ways, settings, downloads and sign-out. It's
skipped unless a server is given; run one locally on the sample library with a test admin
(`MONTERREY_ADMIN_USER`, `MONTERREY_ADMIN_PASSWORD`), then:

```bash
MONTERREY_TEST_SERVER=http://127.0.0.1:18080 MONTERREY_TEST_USER=… MONTERREY_TEST_PASSWORD=… cargo test -p monterrey-core --test server_sync
```
