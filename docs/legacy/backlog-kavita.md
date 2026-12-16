# Kavita and OPDS: a second book server, and catalogs everywhere

> **Archived 15 December 2026.** Kept for its history and evidence. Open work moved to the
> single [backlog.md](../../backlog.md), which cites these story ids. Links were updated for the move; the
> text is otherwise unchanged.

[Kavita](https://www.kavitareader.com) is a self-hosted server for manga, comics and ebooks. It
offers every user an OPDS catalog, with comic page streaming (OPDS-PSE), and has its own reader on
the web. This backlog covers two things:

1. **Setting up Kavita beside Monterrey and using it as an OPDS server.** It runs on the same
   machine, reads the same book folders, and Monterrey's desktop and app browse it as a catalog.
2. **OPDS work everywhere else.** That means catalogs in the app, reading a comic without
   downloading it, more servers and sign-in methods, and Monterrey's own OPDS feed checked
   against real reading apps.

It sits beside the other backlogs and doesn't repeat them:
- [backlog-desktop.md](backlog-desktop.md): **SA-1**, the desktop's catalogs (done).
- [backlogv2.md](backlogv2.md): **F5.1**, Monterrey's own OPDS feed (done); **F5.2**, KOReader
  sync; **F4.2**, single sign-on; **F8.3**, more than one server.
- [backlog-comics.md](backlog-comics.md): server comics.

Where a story here depends on one of theirs, it says so. P0 comes first, P1 next and P2 later.
S is under a day, M a few days, and L a week or more.

## Where things stand

Checked on 2026-12-09 against the working tree, the Kavita wiki (v0.9.1, with Kobo sync coming in
v0.9.2) and a live Project Gutenberg feed.

| Area | Today | Gap |
|---|---|---|
| Monterrey's own OPDS feed | `/opds`, `/opds/v1/` (Atom) and `/opds/v2/` (JSON); Basic sign-in or a catalog token; page streaming for comics (F5.1) | Not tried with real reading apps: **OPDS-10** |
| Catalogs in the desktop app | Add, browse, search and download, Basic sign-in, offline copies (SA-1) | Not checked against Kavita, Komga or Calibre: **OPDS-1**, **OPDS-2** |
| Catalogs in the iPad and Android app | None | **OPDS-5** |
| Catalogs on the web | None (the web reads its own server) | Not planned: the server can proxy instead, **OPDS-9** |
| Reading a comic without downloading it | Desktop reads page-stream links but doesn't use them | **OPDS-6** |
| Kavita | Not set up anywhere | **KAV-1** to **KAV-4** |
| Kavita addresses with an API key in them | The desktop keeps a catalog's address in `state.json` as plain text | **OPDS-4** (P0 before KAV-3) |
| Progress between Monterrey and Kavita | None | **OPDS-8** |
| Progress for KOReader and other OPDS apps | None (README says so) | F5.2, **OPDS-11** |

What Kavita's OPDS offers, from its wiki: one address per user (`/api/opds/<API key>`) with no
password; libraries, series, collections, reading lists, Want to Read and smart filters; search;
pagination on every feed; page streaming. Titles start with a progress mark (⭘ ◔ ◑ ◕ ⬤), and the
first page of a series in progress has a "Continue From" entry. Both can be turned off in each
user's settings.

---

## Epic KAV — Kavita beside Monterrey

**KAV-1 — Kavita in Docker Compose, on the same folders (P0, M)**
- [ ] A `kavita` profile in `compose.yaml` (`docker compose --profile kavita up -d`) running
  `jvmilazz0/kavita`, pinned to a version (0.9.x), on port 5000. It mounts the folders in
  `MONTERREY_LIBRARIES` **read-only** at `/books`, `/comics` and `/manga`, plus a config volume
  at `/kavita/config` beside Monterrey's data. `TZ` comes from the host. Turning it off leaves
  Monterrey as it was.
- [ ] `make kavita-up`, `make kavita-down` and `make kavita-logs`, as for the server.
- [ ] [deploy.md](../../deploy.md) gets a "Kavita beside Monterrey" section covering the desktop and
  NAS, the Raspberry Pi (64-bit; only the official image builds for 32-bit ARM) and the VPS.
  Away from home, it goes behind the same Caddy or Cloudflare Tunnel as Monterrey, on its own
  host name, never plain http. Set Kavita's Hostname setting so its OPDS addresses are right.
  If the proxy runs on another machine, add it to `KnownProxies` in `appsettings.json`.
- [ ] Check on the test VPS first, then on the Pi: memory and CPU while Kavita scans next to
  Monterrey's own scanner, and the time each takes on the sample library.

**KAV-2 — Libraries that both servers read the same way (P0, M)**
- [ ] First run: the owner creates Kavita's admin account in its web page. Nothing is scripted
  with a default password. Add one library per folder, with Kavita's types: Book for EPUB and
  PDF, Manga for manga, Comic (Flexible) for comics.
- [ ] `tools/kavita-check`: lists files that Kavita's scanner would group differently from
  Monterrey's (`comic_names.rs`, the server's comic rules). Kavita expects one folder per series;
  Monterrey also splits archives of several issues (C2.1). The report says what to rename, and
  never renames anything itself.
- [ ] Kavita never writes into the book folders (the read-only mounts make sure). Covers and its
  database stay in its config volume.
- [ ] Both servers see a new file in the same minute: Monterrey's watcher and Kavita's folder
  watching, checked with a copy into each kind of library.

**KAV-3 — Kavita's catalog in Monterrey (P0, S)**
Depends on OPDS-4.
- [ ] Each person copies their OPDS address from Kavita (User settings ▸ 3rd Party Clients) into
  Catalogs on the desktop, and in the app after OPDS-5. The Catalogs page shows where to find it.
- [ ] Kavita's progress marks are taken off titles and shown as the card's progress ring. "Continue
  From" entries show as a Continue shelf at the top.
- [ ] Series, volumes and chapters each open their own page. A chapter downloads as the file Kavita
  serves, keeping its name (`Saga 001 (2012).cbz`), so Monterrey's comic rules can read the issue.
- [ ] Kavita's search finds series, people, collections and reading lists; the results page groups
  them.

**KAV-4 — Keeping Kavita safe and up to date (P1, S)**
- [ ] Kavita's config volume goes into the same backups as Monterrey's database (V1.1), with the
  same number kept. Restoring one never touches the other.
- [ ] Updating: the pinned version moves in a commit after its changelog is read. The deploy notes
  say how to roll back (stop, restore the config volume, start the old version).
- [ ] Each person's API key is a password: the deploy notes say how to make a short,
  non-expiring key for reading apps and how to revoke it, and never to share the address.

---

## Epic OPDS — Catalogs in Monterrey

**OPDS-1 — The desktop's catalogs against a real Kavita (P0, S)**
Depends on KAV-1.
- [ ] Record Kavita's feeds (libraries, a series, a volume, search, a second page, an EPUB and a PDF
  library) with the API key replaced, and add them as fixtures to `core/src/opds/tests.rs`.
- [ ] Browse, search, page, download and read one manga chapter, one comic issue, one EPUB and one
  PDF, and an offline copy, in the desktop app.
- [ ] Kavita covers load. They're keyed by the API key in their address, so check that they're
  never sent anywhere but Kavita.

**OPDS-2 — Komga and Calibre (P1, S)**
- [ ] Komga's `/opds/v1.2/catalog` and `/opds/v2/catalog`, with its email and password.
- [ ] Calibre's content server `/opds`, with and without accounts; check its sort and category
  feeds.
- [ ] A short compatibility table in desktop/README.md: what works with each server.

**OPDS-3 — More ways to sign in (P1, S)**
- [ ] Digest authentication, which Calibre uses over http by default.
- [ ] Bearer tokens, for Monterrey's catalog tokens and servers that offer them.
- [ ] OPDS Authentication 1.0: when a catalog sends an authentication document, the sign-in form
  shows its name and logo and asks for what it asks for.
- [ ] A refused sign-in on a page you already opened asks again, in place, without losing your
  place in the catalog.

**OPDS-4 — Addresses that are secrets (P0, S)**
Kavita puts each person's API key in the address, and other servers put tokens in query strings.
- [ ] The desktop keeps the address in the keychain like a password. `state.json` keeps only a
  label (`kavita.example.org`), and backups never include the key.
- [ ] Pages saved for offline use are keyed by a hash, as now, and keep no full addresses on disk.
- [ ] The address is never logged, and the catalog list shows the host only.
- [ ] Changing the address (a new key) keeps the catalog, its name and its downloads.

**OPDS-5 — Catalogs in the iPad and Android app (P1, L)**
- [ ] The same page as the desktop's: your catalogs, suggestions, add by address, browse, search,
  download into the library (A1.6's queue), and offline copies. The password goes in the iOS
  Keychain or Android Keystore (`flutter_secure_storage`, as for the server).
- [ ] The feed rules are the desktop's. Port `opds.rs`'s parsing and its test fixtures to Dart, or
  have the Monterrey server parse feeds for the app (OPDS-9). Decide which first.
- [ ] On a tablet, a book's page shows its cover, formats and description side by side (TAB-10).

**OPDS-6 — Read a comic without downloading it (P1, L)**
SA-1 left this open.
- [ ] A comic with a page stream (OPDS-PSE) opens in the comic reader straight away. Pages come
  from the stream's address with `{pageNumber}` and `{maxWidth}` (the window's width in device
  pixels), and the next three are fetched ahead. Pages go into the page cache, as a server's
  comic pages do.
- [ ] Your place is kept with the catalog entry, and moves to the downloaded book when you press
  **Download to keep**.
- [ ] Spreads, right-to-left manga and zoom work as for a local comic. Two-page spreads need each
  page's size, so the first look at a page records it.
- [ ] The same in the app (after OPDS-5), where Read online already streams a Monterrey server's
  comics.

**OPDS-7 — Facets, shelves and sorting (P2, M)**
- [ ] OPDS 1.2 facets (`rel="http://opds-spec.org/facet"` with `opds:facetGroup`) and OPDS 2
  facets show as filter chips above the results: Kavita's smart filters, Calibre's sorts,
  Gutenberg's Popular and Latest.
- [ ] Groups in OPDS 2 feeds show as shelves with a "More" link, not one long list.
- [ ] A catalog's shelves you open most are pinned on its first page.

**OPDS-8 — Reading progress with Kavita (P1, L)**
Depends on KAV-3.
- [ ] A book downloaded from Kavita remembers where it came from. **Send my place to Kavita** and
  **Take Kavita's place** are on its details page. Nothing syncs on its own at first: Kavita
  warns that its automatic KOReader sync can undo progress.
- [ ] Use Kavita's KOReader sync API (`/api/koreader/<key>/syncs/progress`), which identifies a
  book by a hash of the file, for EPUB, PDF and archives. Compare it with Kavita's own API, which
  knows chapters and pages: use whichever loses less.
- [ ] Moves to automatic, with the same "jump there or stay" offer as a Monterrey server, once the
  manual version has been right for a month of real use.

**OPDS-9 — The Monterrey server as a catalog proxy (P2, M)**
- [ ] An admin adds an outside catalog (Kavita, Gutenberg) to the server once. Every reader can
  then browse it on the web and in the app, and downloads go into the server's Uploads library.
  The server holds the sign-in, so phones never see a Kavita key.
- [ ] Decide whether this replaces OPDS-5's own parsing in the app.

---

## Epic FEED — Monterrey's own OPDS feed

**OPDS-10 — Checked with real reading apps (P1, M)**
F5.1 was tested by the server's tests and Chromium only.
- [ ] KOReader (Linux desktop and a Kobo if one is at hand), Panels and Chunky on the iPad,
  Moon+ Reader and Librera on Android, Thorium on the desktop. In each one, sign in with a
  catalog token, browse, search, download an EPUB and a comic, and stream a comic where the app
  can. Record the results in README.md's OPDS section.
- [ ] Check both feed versions with an OPDS validator. Fix what it finds, in the server's tests
  first.
- [ ] Add Monterrey's own address to the desktop's suggestions when it's signed in to a server
  (one tap, with a catalog token made for it).

**OPDS-11 — Progress for OPDS reading apps (P1, M)**
- [ ] F5.2's KOReader sync endpoint, built so that the Kavita lessons (hash per file, manual first)
  apply.
- [ ] Optional progress in the feed, as Kavita does: a "Continue reading" entry first, and a
  progress mark in titles for apps that show no progress. Off by default, set per catalog token.

**OPDS-12 — Feed extras (P2, S)**
- [ ] Want to read and Finished shelves, and reading lists from collections, in both feed
  versions.
- [ ] An OPDS Authentication 1.0 document at `/opds/auth`, so apps that support it show a proper
  sign-in.
- [ ] Covers at a thumbnail size in lists (`opds-spec.org/image/thumbnail`), the full size on a
  book's page.

---

## Suggested order

1. **OPDS-4, KAV-1, KAV-2.** Keep keys out of plain files, then run Kavita on the same folders.
2. **KAV-3 and OPDS-1.** Read Kavita from the desktop, with real fixtures.
3. **OPDS-10.** Monterrey's own feed checked with the apps people use.
4. **OPDS-6, OPDS-5, OPDS-3, OPDS-2.** Streaming, catalogs in the app, more servers.
5. **OPDS-8, OPDS-11, KAV-4.** Progress with Kavita and KOReader, backups.
6. **The rest** as P2: OPDS-7, OPDS-9, OPDS-12.

## Open questions

- **Which server should other reading apps use: Monterrey's feed or Kavita's?** Kavita's is richer
  for manga (reading lists, smart filters, progress in the feed) and is known to work with
  Panels, Chunky and KOReader. Monterrey's keeps one set of accounts and one library. Running
  both means two scans, two sets of users and two places to read.
- Should KAV-1 share users between the two? Kavita supports OpenID Connect, and Monterrey plans
  single sign-on (F4.2): one provider for both would avoid two passwords.
- Kavita can also act as the sync server for Kobo readers (from v0.9.2). Is that a reason to run
  Kavita for e-ink readers instead of building F5.3?
- Should Gutenberg's gallery move onto its OPDS catalog now that SA-1 reads it, or keep its own
  page (offline catalog search, featured covers)? For now both stay.
