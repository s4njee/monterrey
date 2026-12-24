# Cafe v1 backlog

This is the short list of work that stands between today's code and a **first release other
people can install and rely on for everyday reading**. It adds no reading features. Everything
else stays in [backlog.md](backlog.md), and nothing from there starts before v1 ships unless it
fixes a story here.

## Who v1 is for

A developer who is comfortable with a terminal, Docker and `adb`, and who wants to try Cafe
without building it. They download files from the GitHub release page, run the server on a
machine at home, and put the app on a phone or tablet with a little extra work.

- **They will accept:** an "unidentified developer" warning with one documented way past it,
  typing a server address, and re-signing the iPad app with their own free Apple ID.
- **They won't accept:** a lost reading place, a crash on a bad file, an upgrade that breaks the
  library, or instructions that only work on the owner's machines.

## v1 is done when

Someone other than the owner follows the README on clean machines and gets all of this:

1. **Server:** running from the published image or binary, with a book open in the browser,
   within 15 minutes.
2. **Desktop:** installed from the release page on Linux or macOS, with a local EPUB open, within
   5 minutes.
3. **Android:** the APK installed and signed in, a book downloaded and read in airplane mode, and
   the new place showing in the browser afterwards, within 15 minutes.
4. **iPad:** the same, installed with a free Apple ID, within an hour.
5. **Two weeks later:** every part updated to the next release, with no place, note, download or
   sign-in lost.

## No paid signing

Decided 16 December 2026: no Apple Developer account for now. v1 ships what can be built for
free, and the docs say plainly what each platform will ask.

| Platform | What ships | What the person installing sees |
|---|---|---|
| Server | Docker image, and one static binary per system | Nothing unusual |
| Linux desktop | `.deb`, `.rpm`, Arch package, Flatpak bundle | Nothing unusual |
| macOS desktop | Universal `.dmg`, ad-hoc signed | Gatekeeper refuses the first launch. **Open Anyway** in System Settings, or one `xattr` command |
| Windows desktop | Unsigned `.msi` | SmartScreen: **More info → Run anyway** |
| Android | APK signed with the project's own key | "Allow installs from this source", and perhaps a Play Protect prompt |
| iPad and iPhone | Unsigned `.ipa` | They sign it with their own Apple ID in a sideloading tool. It needs refreshing every 7 days |

Android is the one place a key is still needed: it refuses an APK with no signature at all. A
key you make yourself is free, and it is what lets one release install over the last.

## How to read this

- **Stories** are `L<area>.<number>` (L for launch). "From" names the story in
  [backlog.md](backlog.md) that this one narrows or replaces for v1.
- **Must** blocks v1. **Should** goes in if it's cheap, and is the first to be cut.
- **Size:** S, M and L, as in the main backlog.
- **Today** describes the code and the GitHub repositories on 16 December 2026, including
  uncommitted work. It was checked by reading code and workflow files. Nothing was built or run.
  "Not checked" means exactly that.

## Order of work

| Step | What it gives | Stories |
|---|---|---|
| **1. Land and go green** | The work is committed and every CI job passes | L1.1–L1.3 |
| **2. One tag, one release page** | A release candidate with every installer on it | L2.1–L2.5, L3.1, L3.2, L4.1–L4.3, L5.1, L6.1, L6.3 |
| **3. The basic loop holds** | Upgrades, bad files, bad networks and expired sign-ins all end well | L3.3–L3.6, L6.4, L7.1–L7.8 |
| **4. Proven by use** | Real devices, a fortnight of daily reading, one outside tester | L5.2, L6.2, L8.1–L8.4 |
| **5. Written down, then tagged** | An install guide that matches the release, then `v1.0.0` | L9.1–L9.6 |

Steps 3 and 5 can run beside step 2. Step 4 needs a release candidate, because it must test what
people will really download.

---

## Area 1 — Land the work

**L1.1 — Commit what v1 depends on (Must, S)** · New
Today about 60 changed files and a dozen new ones are uncommitted on `desktop-d2-server`. They
include the server image workflow, libraries set up in the browser, and the published Compose
file that the README's quick start already describes.
- [x] Commit the work in reviewable pieces and merge it to `main`.
- [x] Nothing the release needs exists only in a working tree.

*Done 16 December 2026:* four commits (`ddae64e`, `7df50c6`, `18c86a1`, `67a67ba`) fast-forwarded
`main`, whose Go, web and Flutter tests and static checks passed locally. The two merged branches
were deleted, and `main` was pushed to `origin` and published to the public repository.

**L1.2 — Green CI (Must, S)** · from B1.1
The 9 December run failed in two places. The Go tests found no sample books: Standard Ebooks
now answers a download with a page that links to the file, and `fetch.sh` now follows that link.
The desktop's `cargo fmt --check` failed, which hid everything after it. `desktop/rust-toolchain.toml`
now pins Rust 1.100.1 for CI, the release builds and local work, and the code is formatted with
it. CI caches the sample library.

Once fmt passed, the jobs behind it ran on GitHub for the first time and found more. On Windows,
the desktop never recognised its own downloaded books: it compared a canonical path
(`\\?\C:\...`) with a plain one, so the storage limit saw nothing used and removing a
download was refused. That is fixed, and the tests now reproduce it on Linux through a symlinked
profile. Two tests used paths the library hadn't stored. The Docker job's smoke test had never
run. Docker Hub's pull limit and a flaky Ubuntu archive broke image builds: base images now come
from Docker's ECR mirror, and apt and the smoke image build retry. The PDF, CBZ and CBR
benchmarks had waited for the library since the desktop began opening on Project Gutenberg.
The server's 2-second resize check is skipped under the race detector.
- [x] Every job passes on GitHub, and a failing job blocks a merge to `main`.
  *Done 16 December 2026:* every job passed on `main` (`ebe52e1` in the public repository: CI,
  the Windows build and the desktop packages; the app builds on `cda244b` and `b126d26`). The
  public repository's ruleset "main: CI must pass" requires the seven CI jobs and one
  "… passed" check from each installer workflow, and blocks force pushes and deleting `main`.
  Those workflows now start for every pull request and skip their builds when it touches none
  of their files, so the required checks always report. Repository admins can bypass the rule,
  which keeps publishing by direct push working; no pull request has been through it yet.
- [x] The desktop job's memory limits are set from its first hosted run.

*Limits set 16 December 2026* from the first hosted run of every benchmark (CI run 49932559760 in
the public repository), about 20% over each case's largest sample: EPUB 720, PDF 980, CBZ 970,
CBR 850 and open/close 1,440 MiB. The hosted runner used 110–230 MiB more than the local
reference. Replaying that run's samples through `perf-report.py` passes;
[PERFORMANCE.md](desktop/PERFORMANCE.md) has the numbers.

**L1.3 — CI builds every installer (Must, M)** · New
Since 16 December, each of these runs for pull requests and pushes to `main` that touch its part:
*App builds* (APK, debug-signed until L5.1; unsigned `.ipa`), *Desktop packages* (four Linux
packages and the universal `.dmg`),
*Desktop Windows build* (`.msi`) and CI's *Server binaries* job (Linux and macOS, Intel and ARM,
with a start-up check). Each keeps its files as a workflow artifact for 14 days.
- [x] A pull request that touches a part builds that part's installer: APK, unsigned iOS app,
  `.dmg`, `.msi`, Linux packages, server binary.
- [x] Release day is never the first time a platform's build runs.

*Done 16 December 2026:* every installer built on GitHub from `main` (commits `cda244b` and
`36995fe` in the public repository): the APK, the unsigned `.ipa`, the universal `.dmg`, the
`.msi` with every desktop test passing on Windows, the `.deb`, `.rpm`, Arch package and
Flatpak, and the four server binaries. Those runs were pushes to `main`; the same workflows are
set to run for pull requests, and no pull request has run them yet. Getting there fixed: Docker
Hub's pull limit (base images now come from Docker's ECR mirror), `hdiutil` "Resource busy" on
macOS (retried), and a Windows bug where the desktop never recognised its downloaded books.

---

## Area 2 — One tag, one release page

**L2.1 — One tag publishes everything (Must, M)** · from B1.2, B1.4
Today a `v*` tag publishes only the server image. A `desktop-v*` tag drafts a release with the
Linux packages. The `.dmg` and `.msi` are workflow artifacts, which expire and need a GitHub
sign-in to download. There are no tags and no releases.
- [x] Pushing `v1.2.3` produces one draft release holding the server binaries, the four Linux
  packages, the `.dmg`, the `.msi`, the APKs, the `.ipa` and `SHA256SUMS`, and pushes the image.
- [x] If one platform fails, the draft stays a draft and says what is missing.
- [x] File names say what they are without reading the docs, for example
  `cafe-desktop_1.2.3_amd64.deb` and `cafe-android_1.2.3_arm64.apk`.

*Done 17 December 2026:* [release.yml](.github/workflows/release.yml) runs on `v*` tags and calls
each installer workflow with the version. Running it by hand rehearses a version without
publishing. The `1.0.0-rc.1` rehearsal on the public repository built all 14 files with no
platform missing, and its checksums verified. An earlier rehearsal stopped at the last step, and
its notes listed what was missing. Tagging `v1.0.0-rc.1` then drafted
[the release](https://github.com/s4njee/cafe/releases/tag/v1.0.0-rc.1) with the 14 files and
`SHA256SUMS`, and pushed the image.

**L2.2 — One version number (Must, S)** · New
Today the app is `1.0.0+1`, the desktop is `0.1.0`, and the server takes its version from the
tag. The app's About box has `1.0.0` typed in.
- [x] One version is set in one place. The tag fails early if `pubspec.yaml`, `Cargo.toml` or
  `tauri.conf.json` disagree with it.
- [x] Android's version code rises with every release, without anyone editing it.
- [x] Every client shows its real version and commit. The server's shows in Admin and
  `/api/info`.

*Done 17 December 2026:* `tools/release/version.sh set 1.2.3` writes `pubspec.yaml` and
`desktop/Cargo.toml`. `tauri.conf.json` no longer has a version of its own. The release's first
job fails if the tag and the files disagree. The version code comes from the tag: X·1000000 +
Y·10000 + Z·100, plus the rc number, or 99 for the release itself. `1.0.0-rc.1` is 1000001 and
`1.0.0` is 1000099. All three APKs carry it, and so does the `.ipa`. Packages keep the
digits-only version (`1.0.0`), as MSI and iOS require. The About boxes, Admin and `/api/info`
show the full version and the commit, for example `1.0.0-rc.1 (ba89c90)`. Other builds show
`dev` or `1.0.0-dev` with the commit.

**L2.3 — Checksums instead of signing keys (Must, S)** · from B1.4
Today the desktop release job stops unless a GPG key is configured.
- [x] The release carries `SHA256SUMS` and GitHub build attestations, so
  `gh attestation verify <file> --repo <owner>/<repo>` proves a file came from this workflow.
- [x] GPG signing becomes optional: used when a key is configured, skipped when not.

*Done 17 December 2026:* on `v1.0.0-rc.1`, `sha256sum -c` passed, and `gh attestation verify`
traced the `.deb` and the Linux server to `release.yml` at the tag. No GPG key is configured, so
the release went ahead without signatures.

**L2.4 — Release candidates (Must, S)** · New
- [x] A tag such as `v1.0.0-rc.1` makes a pre-release and doesn't move the image's `latest`.
  *17 December 2026:* `v1.0.0-rc.1` is a draft pre-release. Its image has only the
  `1.0.0-rc.1` tag; `latest`, `1.0` and `1` don't exist yet.
- [ ] Every story in step 4 is checked on a candidate, not on a build from source.

**L2.5 — Released from the public repository (Must, S)** · New
People download from the public repository, so the tag, the workflow run and the secrets must
live there. Today publishing to it is a manual step.
- [x] One script publishes: it prepares the public history, scans for secrets and private
  addresses, pushes, and tags.
- [ ] The Android key is an Actions secret on the public repository, and the image package is
  public. *The package is public: it took the repository's visibility, and an anonymous pull
  of `ghcr.io/s4njee/cafe:1.0.0-rc.1` ran and reported its version. The Android key waits for
  L5.1.*
- [ ] The first candidate proves the whole path before `v1.0.0` is tagged. *`v1.0.0-rc.1` proved
  tag → builds → draft → image. A candidate with the Android key (L5.1) still has to.*

*17 December 2026:* `tools/release/publish.sh [--dry-run] [vX.Y.Z]` does the following:
- Clones `main` and rewrites the private text from a local, ignored file.
- Checks that none of that text is left.
- Scans the new commits with gitleaks.
- Pushes only if the public `main` fast-forwards.
- With a version, tags the release on both repositories.

It published L2's commits and tagged `v1.0.0-rc.1`.

---

## Area 3 — A server that installs and stays up

**L3.1 — The first published image (Must, S)** · from B1.2
The workflow, the Compose file and the quick start are written. No image has been published.
- [ ] Follow the README's quick start on a clean machine, on Intel and on ARM, using the
  candidate's image.

**L3.2 — A server binary with no Docker (Must, M)** · New
Today the server is a static Go binary with no C code, so it cross-compiles as it is. Two things
tie it to the container: the web reader is a separate folder (`MONTERREY_WEB_DIR`), and the
defaults are `/data` and `/books`.
- [ ] The web reader is built into the binary. `MONTERREY_WEB_DIR` still overrides it.
- [ ] `monterrey --data <folder> --books <folder>` starts a server. With neither a setting nor
  `/data` present, it exits with a message that shows this command.
- [ ] The release has archives for Linux x86_64 and ARM64 and for macOS, each with the licence
  and an example systemd unit.
- [ ] CI starts each Linux binary and checks `/healthz` and the version in `/api/info`.

**L3.3 — First-run mistakes explain themselves (Must, S)** · New
Not checked: what the server says in each case below.
- [ ] Try each: a data folder the server's user can't write (the usual Compose mistake), a books
  folder it can't read, an empty books folder, and a port already in use.
- [ ] Each one says which folder or port, which user, and what to change, in the log and where
  possible in the browser. None leaves a container restarting in a loop with no clear reason.

**L3.4 — Upgrades that can't lose the library (Must, M)** · from B1.8
The server already refuses a database from a newer version, and backs up nightly.
- [x] Before a migration, the server backs up the database and logs where. A failed migration
  leaves the database as it was and says how to go back. *24 December 2026: see B1.8.*
- [ ] CI opens a database made by the previous release with the new server. Before `v1.0.0`, a
  copy of the owner's live database stands in for it.
- [ ] `monterrey backup` then `monterrey restore` returns the same library, in a test. The
  install guide has the steps, not only the owner's deploy notes.

**L3.5 — Old clients say "please update" (Must, S)** · from B1.9
Today the server reports `apiVersion: 1`, and the app checks it when it connects. No such check
was found in the desktop.
- [x] The desktop checks it too. Both say plainly to update the app or the server, whichever is
  older. *24 December 2026: see B1.9.*
- [ ] One written rule: every 1.x client works with every 1.x server.

**L3.6 — Security review before strangers run it (Must, M)** · from B14.4, B13.1
The install guide will lead people to put a server on the internet.
- [ ] A content security policy that still lets EPUBs draw, and scripts in books blocked.
- [ ] Cookies, upload limits (zip bombs, paths that escape), image sizes, and rate limits beyond
  sign-in are checked. Each fix has a test.
- [ ] `SECURITY.md` says how to report a problem privately.
- [ ] *(Should)* The desktop keeps catalog addresses that contain keys in the keychain (B13.1).

---

## Area 4 — Desktop installers

**L4.1 — Linux (Must, S)** · from B1.4
The four packages passed offline on X11 and Wayland from a candidate build.
- [ ] Build them from the release tag, and install each from the release page on a real desktop.
- [ ] Check the launcher icon, opening a book from a file manager, and the Flatpak's file dialog.
- [ ] Installing a newer package over an older one keeps the library, settings and notes.

*17 December 2026, on Arch with KDE Plasma 6 (Wayland):* the release's Arch package and Flatpak
installed from `v1.0.0-rc.1`. Opening an EPUB, a PDF and a CBR through the file manager's
launcher worked with the app closed and with it running (the running app took the files).
Building from this commit and installing over rc.1 kept the library and the settings store
byte for byte, for both the Arch package (a real pacman upgrade) and the Flatpak.

Two bugs found and fixed (next candidate):
- **Wrong window icon.** The window showed Wayland's generic icon in its title bar. Its app id
  was `monterrey`, which no desktop file is named after. The app now calls itself
  `dev.monterrey.Monterrey`, and every package installs a desktop file of that name. The `.deb`
  and `.rpm` now also ship the AppStream metainfo.
- **Logout looked like a crash.** Logging out or shutting down (SIGTERM) killed the app. The next
  start said it had not closed cleanly and didn't reopen the book. It now quits as Quit does.
  Checked with the Arch package and inside the Flatpak.

Also fixed: AppStream, and so `flatpak list` and app stores, said 0.1.0. `version.sh` now keeps
the metainfo's newest release in step.

Still to do:
- The `.deb` and `.rpm` on a real Ubuntu and Fedora desktop. So far they have run only in CI's
  container smoke.
- The Flatpak's file dialog and drag and drop, by a person.
- Candidates of one version share the package version (`1.0.0`), so `rpm -U` won't install rc.2
  over rc.1. Use `dnf reinstall`.
- The Arch package is still named `monterrey-desktop-git` (L9.6).

**L4.2 — macOS, unsigned (Must, M)** · from B1.5
A universal `.dmg` builds with an ad-hoc signature and reads all four formats. It is a workflow
artifact, not part of a release. It has only been run from a local build, which Gatekeeper
doesn't question.
- [ ] Download the `.dmg` from the release page in a browser on a clean Mac, and write down
  exactly what macOS 15 and the current macOS say and the steps that open it: **Open Anyway**
  under Privacy & Security, and `xattr -dr com.apple.quarantine` as the terminal route.
- [ ] After that first launch: the file picker, drag and drop, the Keychain, and Finder opening
  a book while the app is closed and while it's running.
- [ ] Replacing the app with a newer one keeps the library and the saved sign-in.

*17 December 2026, macOS 26.6.2 over SSH:* the downloaded `.dmg` matches `SHA256SUMS`, and
`spctl` rejects the ad-hoc app ("no usable signature"). Opening it held the launch, which is what
macOS does while its dialog is on screen. The dialog's wording needs a person at the Mac.

The planned terminal route, `xattr -dr com.apple.quarantine /Applications/Monterrey.app`, fails
with "Operation not permitted" for every file: macOS's App Management protection guards
/Applications. Clearing the flag on the downloaded `.dmg` before opening it,
`xattr -d com.apple.quarantine ~/Downloads/cafe-desktop_*.dmg`, does work, and the app copied
from it carries no flag. Its launch over SSH was still held, so it needs checking by hand.
 — Windows, as a preview (Should, M)** · from B1.6
An unsigned `.msi` builds in CI. The installed app has never been checked.
- [ ] The `.msi` is on the release page, labelled a preview.
- [ ] On a clean Windows 11 machine: get past SmartScreen, open each format from Explorer, close
  and reopen at the same place. Write down what SmartScreen says.
- [ ] If this can't be checked before v1, the label says "not yet tested once installed".

---

## Area 5 — Android

**L5.1 — An APK that updates in place (Must, M)** · from B1.3
Today release builds are signed with the debug key, which differs on every machine, so a build
from CI can't install over the last one. CI builds no APK.
- [ ] Create a release key. Keep it in the Actions secrets and in one backup off GitHub, and
  write down where. Losing it means everyone reinstalls.
- [ ] The release has an ARM64 APK and a universal one.
- [ ] Installing a newer APK over an older one keeps the sign-in, downloads and unsent changes.
- [x] Moving from a debug-signed build is documented: remove the old app first. *24 December 2026.*

**L5.2 — Install it the way a stranger would (Must, S)** · from B2.1
Today the app has never run on a physical Android device.
- [ ] On a real phone or tablet, download the APK in the browser and install it. Then install
  one with `adb install`. Write both down, with what Play Protect says.
- [ ] Find out what Google's developer verification for sideloaded apps means today for an APK
  signed with a private key, and say so in the guide.
- [ ] *(Should)* Obtainium can follow the release page and install updates.

---

## Area 6 — iPad and iPhone without a paid account

**L6.1 — An unsigned `.ipa` on the release page (Must, M)** · from B1.3
Today the only route is `tools/deploy.sh ios`, which builds on the owner's Mac over SSH. The app
asks for no entitlement beyond the default keychain, which a free account allows.
- [ ] CI builds the app without signing and packages it as `cafe-ios_<version>.ipa`.
- [ ] The app doesn't depend on its bundle id staying the same, because sideloading tools change
  it: sign-in storage, background downloads and finding the server all still work.

**L6.2 — Install and refresh with a free Apple ID (Must, M)** · from B1.3
A free account's signature lasts 7 days and allows three such apps on a device.
- [ ] Try the `.ipa` with AltStore, SideStore and Sideloadly on a real iPad. Pick the one to
  recommend, and name one fallback.
- [ ] Write the steps from nothing: the tool, Developer Mode, trusting the profile, and allowing
  Local Network access.
- [ ] Let it expire, then refresh. Downloads, the sign-in and unsent changes are all still there.
- [ ] The guide says honestly what this costs: a refresh every week, by hand or by the tool.

**L6.3 — Build it yourself on a Mac (Should, S)** · from B1.3
- [ ] One command on the Mac itself builds and installs on a connected device with a free
  Personal Team, with no SSH or build agent.

**L6.4 — The browser as the no-install route (Should, S)** · from B2.8
Today the web app has a home screen icon but no web app manifest.
- [ ] The library and all three readers work in Safari on an iPad: safe areas, hiding toolbars,
  tap zones, no accidental zoom.
- [ ] **Add to Home Screen** opens Cafe full screen with its own name and icon. The guide offers
  this to anyone who doesn't want to sideload. It needs a connection.

---

## Area 7 — The basic loop holds

The loop is: connect, browse, download, read, close, reopen elsewhere. These stories are about
what happens when something goes wrong in it.

**L7.1 — Connection problems say what to do (Must, M)** · New
Today iOS allows plain `http` only to private and Tailscale addresses and local names. Android
allows it and the app checks the address itself. Not checked: the message in each case below.
- [ ] Try each on Android, iOS and the desktop: wrong port, server stopped, `http` to a public
  name, a self-signed certificate, a wrong password, and a server that has no account yet.
- [ ] Each message names the problem and the next step. None is a raw exception or a spinner
  that never ends.
  *(17 Dec, in code: the app and the desktop now tell apart a refused port, a name that isn't
  found, a timeout, a self-signed certificate and `https` to an `http` server, each with what to
  try (`app/test/connection_messages_test.dart`, `desktop/core/tests/connection_messages.rs`).
  Before, a server with no account yet said the password was wrong; now both say to create the
  administrator account in a browser. When the server ends an app's sign-in, the sign-in screen
  says why and that downloads and unsent reading are kept. The desktop keeps the client's own
  words in brackets after its message. Seen on an Android 16 emulator for a wrong port, `https`
  to an `http` server, a self-signed certificate, `http` to a public name, a wrong password and
  a server with no account: each showed its message. Not yet on iOS or the desktop app.)*
- [ ] When the home address stops answering and there's an away address, the switch needs no
  action.

**L7.2 — A bad file never takes the app down (Must, M)** · New
The server lists files it can't read in Admin.
- [x] Add a set of broken files to the sample library: empty, cut short, the wrong extension, an
  EPUB with DRM, a PDF with a password, a comic with no images, and one page 20,000 pixels wide.
  *(17 Dec: `make_fixtures.py` writes them to `Books/Fixtures/Broken` and `Comics/Broken`.)*
- [x] The server scans the whole set without stopping and lists each with a reason.
  *(17 Dec: `TestScanListsBrokenFiles`. Before, an empty EPUB was skipped without a word and the
  DRM book was listed as readable. Reasons now say what is wrong and what to do, with the
  parser's words in brackets; empty comic archives stay placeholders. The comic with the wide
  page is listed and opens.)*
- [ ] On every client, opening any of them shows a message and returns to the library. The DRM
  message says Cafe doesn't open protected books.
  *(17 Dec, in part: the desktop names each one (`tests/broken_files.rs`); it refuses the wide
  page comic by its own 16,384-pixel limit, with a message. The app checks an EPUB for DRM
  before opening it, and the server answers a DRM book indexed by an older version with the
  DRM message, which the web reader now shows. The app and web never see the other files,
  since the scan doesn't list them. On an Android 16 emulator the comic's 20,000-pixel page
  opens, fitted to the width.)*

**L7.3 — The place never moves (Must, S)** · from B2.3
- [x] An automated test opens an EPUB mid-chapter, then rotates, resizes and opens the sidebar
  20 times. It ends in the paragraph where it started.
- [x] A PDF, a comic and a fixed-layout EPUB end on the same page.
  *(17 Dec: `web/e2e/place-holds.mjs`, in the web reader, which is also the desktop's. Each
  round turns the window to portrait and back and opens and closes the sidebar, checking the
  place after every step; all four formats held for 20 rounds, and the saved EPUB place didn't
  move. Run it against a disposable server with the sample library. The app's reader is
  separate and isn't covered by this.)*

**L7.4 — Offline for a long time, then back (Must, M)** · New
The app queues changes made offline, and tests cover replaying them. Sessions last 30 days by
default. Not checked: whether an app's token expires the same way, and what happens to unsent
changes if it does.
- [x] A device kept offline for a week, with reading, highlights and a bookmark, sends everything
  when it returns.
- [x] A device whose sign-in expired or was revoked while offline asks to sign in again, then
  sends its unsent changes. Its downloads stay.
  *(17 Dec, both in `app/test/offline_return_test.dart`: the app's own session and database
  against a local server. Changes a week old, retried 40 times, are all sent; a revoked token
  signs the app out with a reason, keeps the queue and the download, and sends all three after
  signing in again. App tokens never expire on their own: device tokens have no expiry, only
  revocation (`server/internal/httpapi/auth.go`). The test found that the app refused `http` to
  `127.0.0.1`; loopback now counts as local.)*
- [x] Two devices that read the same book offline meet at **Jump or Stay**, and neither place is
  lost without that question.
  *(17 Dec, in tests: the server keeps the place read last whatever order they arrive in
  (`TestSyncAcrossSessions`); the app asks when the server's place is newer and differs by more
  than a page (`sync_test.dart`); Stay saves this place after the other device's even with a
  slow clock (`offline_return_test.dart`). Not yet tried with two devices.)*

**L7.5 — Downloads survive interruptions (Must, S)** · New
- [ ] A download continues or restarts cleanly after each of: the app being closed by the
  system, a restart of the device, a restart of the server, and a move between home and away.
- [ ] A full device stops the download with a message and leaves no half file listed as a book.
  *(17 Dec, in code: the app has the downloader refuse a book that wouldn't leave 200 MB free
  before it writes anything, and says the device has no room (`downloads_test.dart`, which also
  checks a part file isn't a book); the desktop says its disk is full instead of "can't be
  reached". Already tested: the app's queue comes back from the downloader's records after the
  app is killed, and a paused download resumes from its part with the new address and sign-in.
  Not yet seen on a device, nor a device restart or a server restart.)*

**L7.6 — The Android landscape PDF bug (Must, S)** · from B6.1
- [ ] Reproduce the PDF that drew below its frame on 9 December. Fix it or report it to the
  plugin, with a test file in the sample library.
  *(17 Dec: reproduced with the sample library's `field-guide.pdf` on an Android 16 emulator.
  In landscape the page fills the width and its lower two thirds are below the screen. Cause:
  the plugin maps "fit page" to Readium's `Fit.CONTAIN`, which `readium-adapter-pdfium` 3.4.0
  ignores, leaving the viewer's fit-width default. The fix belongs in the plugin; the report is
  drafted in `docs/upstream/flutter-readium-pdf-fit-contain.md`, not filed yet.)*

**L7.7 — Updates keep what's on the device (Must, S)** · New
- [x] The app's local database has a migration test from the first release candidate's schema
  onward. The desktop's profile has the same.
- [x] No update asks for a sign-in again or downloads a book again.
  *(17 Dec: `app/test/upgrade_test.dart` opens `test/fixtures/rc1-library.sql` (schema 3, one
  of each record) with an rc.1 sign-in, offline: still signed in, the book still downloaded,
  the queue, marks, settings and place intact. `desktop/core/tests/upgrade.rs` does the same for
  a schema 1 profile with its keychain entry and a downloaded server book; renaming the keychain
  entry fails it, and `keychain.rs` pins the service name. A schema change must keep both
  passing.)*

**L7.8 — A library of ordinary size (Should, S)** · from B16.11
- [ ] With 5,000 books, the first scan finishes without help, and the library opens within
  2 seconds and scrolls without stalling on the web, the app and the desktop. Record the numbers.
  *(17 Dec, on the development machine: the first scan of 5,000 EPUBs with covers took 34 s
  (10 s without covers, `TestPerformance5000`), and an unchanged rescan 20 ms; `/api/books`
  answers in 6–27 ms. The web library showed its first 32 books in 80–105 ms, each further page
  of 32 in 67 ms, with no main-thread task over 50 ms while scrolling 352 books
  (`web/e2e/library-5000.mjs`). The desktop's catalog filters 5,000 books in 23 ms (median);
  its library screen is the web one. The app is not yet measured.)*

---

## Area 8 — Proven by use

**L8.1 — An evening on real devices (Must, M)** · from B2.1
Today the app has run on emulators, simulators and one iPad Air.
- [ ] On one real Android device and one iPad, from the release candidate: sign in at home and
  away; download a novel, a PDF and a comic; read each for 15 minutes in airplane mode with a
  highlight, a note and a bookmark; reconnect and find them on another device.
- [ ] Rotation, the screen sleeping, and a call or another app interrupting all leave the place
  where it was.
- [ ] Whatever breaks becomes a story here.
- [ ] *(Should)* The same on an iPhone and on a second Android size.

**L8.2 — A fortnight as the only reader (Must, M)** · New
- [ ] The owner reads only in Cafe for 14 days, on installs made from the release page: server,
  desktop, one tablet, one phone.
- [ ] It includes at least one server update and one app update in the middle.
- [ ] Every surprise is written down the day it happens. v1 waits until a week passes with none
  that loses data or stops reading.

**L8.3 — One person who isn't the owner (Must, S)** · New
- [ ] Someone follows the README with no help, on their own machines, while the owner watches
  and says nothing. The five points under [v1 is done when](#v1-is-done-when) are the script.
- [ ] Every place they stop or guess becomes a fix to the docs or the product.

**L8.4 — A checklist before each release (Must, S)** · from B2.2
- [x] One page lists what to check on each installer before a tag: install, open each format,
  sync a place, update from the last release. Results go in a dated table in
  `docs/release-checks.md`. *24 December 2026:* written; not used on a release yet.

---

## Area 9 — Written down

**L9.1 — An install guide built around the release page (Must, M)** · New
Today the README's quick start covers the server. For the apps it says to build from source, and
[deploy.md](deploy.md) describes the owner's own machines.
- [ ] The README's **Get started** links each platform to its file on the latest release and to
  the steps for it, including the exact way past each unsigned-build warning.
- [ ] No step in the guide names the owner's machines, addresses or accounts.
- [ ] Badges and claims match what exists. Nothing implies a store listing.

**L9.2 — Reading away from home (Must, S)** · New
- [ ] One recommended recipe, tested: Tailscale, with the app's away address, and
  `tailscale serve` where `https` is needed.
- [ ] One alternative: a Cloudflare Tunnel or a reverse proxy, with its limits stated, such as
  Cloudflare's 100 MB cap on uploads.
- [ ] A plain warning against putting plain `http` on the internet.

**L9.3 — Known limits, stated up front (Must, S)** · New
The README and [app/README.md](app/README.md) disagree with the main backlog in places, for
example on whether bookmarks sync.
- [ ] One table says what each client can and can't do in v1, taken from the main backlog's
  **Where Cafe stands** and checked against the release candidate.
- [ ] The README's feature list is corrected to match it.

**L9.4 — A bug report worth reading (Must, S)** · New
Today there are no issue templates, and no single way to collect logs.
- [ ] The guide says where each part's logs are. Each client has **Copy diagnostics**: version,
  commit, system, and the server's version, with no addresses, names or book titles.
- [ ] A bug report form asks for the part, the version, how it was installed, and the steps.

**L9.5 — Release notes people can act on (Must, S)** · from B1.8
Today the desktop's release notes are a test log.
- [ ] Each release's notes start with anything that needs action when updating, then what
  changed, in plain language. Test evidence moves to its own file.

**L9.6 — One name on what people download (Should, S)** · New
Today the repository and the Android app say Cafe, the desktop app and its packages say
Monterrey, and the README uses both.
- [ ] Decide which name appears on installers, app names and window titles
  (see [Decisions](#decisions-needed)), and make them agree. Settings and commands keep
  `monterrey`.

---

## Decisions needed

| Decision | Holds up | Suggestion |
|---|---|---|
| Which name goes on installers and app names? | L2.1, L9.6 | Cafe wherever a person sees it. `monterrey` stays in commands and settings. |
| One version for every part, or one each? | L2.2 | One. People will ask "which version are you on?" once. |
| Is the first release `1.0.0`? | L2.4 | Yes, after as many `rc` tags as it takes. |
| Which iPad sideloading tool does the guide recommend? | L6.2 | Decide after trying all three on a real iPad. |
| Is Windows in v1? | L4.3 | As a labelled preview only. |
| Sign the Linux packages with GPG now? | L2.3 | Later. It's free, but a key to guard is one more thing to get wrong before v1. |
| Is there a physical Android device to test on? | L5.2, L8.1 | v1 needs one. An emulator can't show installs, Play Protect or real radios. |
| Which Android and iOS versions does v1 claim? | L9.1 | The stated minimums stay. The guide lists the versions actually tested. |

## Not in v1

These stay in [backlog.md](backlog.md). None is needed to install Cafe and read with it.

- **New reading features:** series, reading lists, read aloud, PDF highlights, CB7 and CBT on the
  server, catalogs in the app, and bringing the web and desktop level with the app (Epics 3–13).
- **Accessibility passes** (B15.1–B15.4). These are the first work after v1. The known limits
  page says they haven't been done.
- **Performance targets** beyond L7.8's sanity check (Epic 16).
- **Paid signing:** TestFlight, a notarized macOS app, a signed Windows installer (B1.5, B1.6).
- **App stores,** F-Droid, Flathub and the AUR.
- **Updates from inside the apps** (B1.7). People watch the release page, or use Obtainium.
- **Invites, roles, two-factor and single sign-on** (B14.2, B14.3).
- **Offline reading in the browser** (B12.1), and opening a file in the app with no server
  (B11.3).
- **More targets:** ARM Linux desktop packages, a Windows server binary, 32-bit ARM.
- **Backups off the machine** (B1.10). v1 documents restoring the backups it already makes.

## How this maps to the main backlog

| Here | Main backlog |
|---|---|
| L1.2 | B1.1 |
| L2.1, L2.3, L3.1, L4.1 | B1.2, B1.4 |
| L3.4, L9.5 | B1.8 |
| L3.5 | B1.9 |
| L3.6 | B14.4, B13.1 |
| L4.2, L4.3 | B1.5, B1.6, without signing |
| L5.1, L6.1–L6.3 | B1.3, with the Apple decision made |
| L5.2, L8.1 | B2.1 |
| L6.4 | B2.8, Safari on an iPad only |
| L7.3 | B2.3 |
| L7.6 | B6.1 |
| L7.8 | B16.11, at a tenth of the size |
| L8.4 | B2.2 |

When a story here is finished, tick it here and tick the matching boxes in the main backlog.
Stories marked New have no match there.
