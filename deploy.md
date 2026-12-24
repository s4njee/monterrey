# Deploying Monterrey

Monterrey runs in two places:

- **The server** runs in Docker on a Linux machine. It serves the library, the API and the
  web reader (open it in any browser on the LAN).
- **The iOS app** is built on a Mac and installed on an iPad or iPhone. Linux can't build iOS apps,
  so `tools/deploy.sh` copies the app to the Mac over SSH, builds it there with Xcode, and
  installs it on a device connected to the Mac.

```bash
tools/deploy.sh server    # build and (re)start the server, wait until it is healthy
tools/deploy.sh ios       # build on the Mac and install on the device in deploy.env
tools/deploy.sh all       # both
tools/deploy.sh status    # server URL, health, setup state and last library scan
tools/deploy.sh devices   # devices connected to the Mac, and your Apple signing teams
```

There are also `make deploy-server`, `make deploy-ios` and `make deploy-status` aliases.

## Example setup

The names, addresses and folders in this guide are examples. Put your own in their place.

| | |
|---|---|
| Server | <http://192.168.1.10:8080>, Docker Compose project `monterrey`, restarts automatically |
| Admin | `root`, created on first start from `MONTERREY_ADMIN_USER`/`MONTERREY_ADMIN_PASSWORD` in `.env` |
| Discovery | Advertised on the LAN as **"Monterrey on homeserver"** (`_monterrey._tcp`, host `monterrey-homeserver.local`) |
| Books | `/mnt/media/ebooks` as the library "Library", and `~/ebooks` as "Home ebooks", both mounted read-only |
| Comics | `/mnt/media/comics` mounted read-only at `/comics`. "Marvel" is `Marvel/` plus chronology parts 01–04 (1939–1979), comics only (see below) |
| Data | `./data` (SQLite database, covers, cache) |
| Mac | `192.168.1.20`, which builds and installs the app on the iPad Air (M2) |

The server indexes **EPUB, PDF, CBZ, CBR, CB7 and CBT** files. Files it can't read in the books folder
are ignored, including audiobooks. Since PDF support (backlog F1.1) the piano
scores and other PDFs in these folders are indexed as books too. A book that is in both
folders appears twice, once in each library.

Plain text, Markdown and web pages are listed too, as books with chapters. So are MOBI, AZW3 and FB2
books, when the server has Calibre: see [Kindle and FB2 books](#kindle-and-fb2-books).

## Server

### One-time setup

1. Create `.env` from the example and set at least `BOOKS_DIR`:

   ```bash
   cp .env.example .env
   ```

   Libraries are added in the browser (Admin → Libraries) from the folders in `BOOKS_DIR`.
   To fix them in settings instead, `MONTERREY_LIBRARIES=Library=/books` makes the whole
   folder one library, and `Books=/books/Books,Comics=/books/Comics` splits it by subfolder.
   `MONTERREY_UID`/`GID` must be able to read `BOOKS_DIR`. All options are described in
   `.env.example`.

   **More folders.** To serve folders from elsewhere on the machine (here `~/ebooks`), mount them
   in `compose.override.yaml` (gitignored; Docker Compose merges it automatically) and give each
   one a library name in `.env`:

   ```bash
   cp compose.override.example.yaml compose.override.yaml   # then edit the path
   ```

   ```yaml
   # compose.override.yaml
   services:
     monterrey:
       volumes:
         - /home/you/ebooks:/ebooks:ro
   ```

   ```bash
   # .env
   MONTERREY_LIBRARIES=Library=/books,Home ebooks=/ebooks
   ```

   `tools/deploy.sh server` checks that every mounted folder exists before it starts the
   server, and `tools/deploy.sh status` shows the book count for each library.

   **A library from several folders.** Separate the folders with `;`. Book paths are kept
   relative to the folder that holds them all. `MONTERREY_COMIC_LIBRARIES` lists the
   libraries that show only comics (CBZ and CBR), so the PDFs, pictures and audio among
   them aren't listed as books. For the Marvel comics on the home server (see
   [backlog-comics.md](docs/legacy/backlog-comics.md)):

   ```yaml
   # compose.override.yaml
   services:
     monterrey:
       volumes:
         - /mnt/media/comics:/comics:ro
   ```

   ```bash
   # .env (one line)
   MONTERREY_LIBRARIES=Library=/books,Home ebooks=/ebooks,Marvel=/comics/Marvel;/comics/Complete Marvel Comics Chronology Part 01 (1939-1949);/comics/Complete Marvel Comics Chronology Part 02 (1950-1959);/comics/Complete Marvel Comics Chronology Part 03 (1960-1969);/comics/Complete Marvel Comics Chronology Part 04 (1970-1979);/comics/Complete Marvel Comics Chronology Part 05 (1980-1989);/comics/Complete Marvel Comics Chronology Part 06 (1990-1999);/comics/Complete Marvel Comics Chronology Part 07 (2000-2009);/comics/Complete Marvel Comics Chronology Part 08 (2010);/comics/Complete Marvel Comics Chronology Part 09 (2011);/comics/Complete Marvel Comics Chronology Part 10 (2012);/comics/Complete Marvel Comics Chronology Part 11 (2013);/comics/Complete Marvel Comics Chronology Part 12 (2014);/comics/Complete Marvel Comics Chronology Part 13 (2015);/comics/Complete Marvel Comics Chronology Part 14 (2016);/comics/Complete Marvel Comics Chronology Part 15 (2017);/comics/Complete Marvel Comics Chronology Part 16 (2018);/comics/Complete Marvel Comics Chronology Part 17 (2019)
   MONTERREY_COMIC_LIBRARIES=Marvel
   ```

   Parts 05–17 hold only empty placeholders for the comics that were moved into
   `Marvel/`, but their names and folders carry each comic's date, so they're in the
   library too: comics whose own names have no date take it from them. Empty files are
   never listed as books.

   The first scan of a big comics library reads every page's size (for two-page
   spreads) and makes covers. On the home server, 1,538 of the Marvel comics (58 GB) took 3 minutes,
   with a 16 MB database and 242 MB of covers, so the whole set (about 23,000 comics) should
   take under an hour, with about 250 MB of database and 4 GB of covers in `./data`.

   A scan that finds 100 new files or more lists them all first, without covers, page sizes or
   text to search. You can browse and read them while the second pass fills those in, on half of
   the processor. The admin page shows how far each pass has got. A server that's stopped on the
   way carries on with its next scan. Kindle and FB2 books are listed in the second pass.

2. Start it:

   ```bash
   tools/deploy.sh server
   ```

3. Open the URL it prints (the machine's LAN address, e.g. `http://192.168.1.10:8080`) and
   create the admin account. That account is also used to sign in from the app. You can
   [invite more readers](#readers-and-invites) in **Admin → Readers**.

   Or skip the setup page: set `MONTERREY_ADMIN_USER` and `MONTERREY_ADMIN_PASSWORD` in `.env`, and
   the server creates that admin on startup while it has no accounts. It never changes an existing
   account, so editing these values later does nothing. Setup through the web page requires at
   least 10 characters. A shorter password set here is accepted, because you chose it explicitly,
   but the server logs a warning. Anyone on your network who guesses it gets admin access.

   To change a password later, use **Admin → Password** (or **Account → Password**) on the
   web, or **Settings → Change password** in the app. A new password needs at least 10
   characters. Changing it signs out your other devices and browsers, but the one you used
   stays signed in.

### Updating

After pulling new code, run `tools/deploy.sh server` again. It rebuilds the image and
recreates the container. Reading state stays in `./data`. With the published image, run
`docker compose pull && docker compose up -d` instead.

**Admin → Server** shows when a newer release exists and what changed in it, breaking changes
first. For that the server asks GitHub once a day, which sees the server's address and nothing about
your library. Turn it off there, or with `MONTERREY_UPDATE_CHECK=false`.

**The database.** A new version may have to change the database when it first starts. It copies it
to `./data/backups/before-update-<date>-<time>-v<number>.db` first, and logs where. The last three
such copies are kept, apart from the nightly ones.

- **If the change fails,** the server puts the database back as it was and stops. The log says why,
  and which version to start again. If there's no room for the copy, it stops before changing
  anything.
- **To go back to the older version later,** stop the server, [restore](#backups) that copy, and start
  the older version. What was read since the update is lost. An older version won't open a newer
  database, and its log names the copy to restore.

**Apps.** The app and the desktop tell the server their version. If a new server no longer works with
an old one, that one says to update it. Until then it keeps what it has to send, and downloaded books
still open.

### Discovery on the network

The server announces itself over mDNS/Bonjour as a `_monterrey._tcp` service, so the
app's connect screen lists it under **On this network** and nobody has to type an
address. Settings in `.env`:

- `MONTERREY_NAME`: the name apps show. The default is "Monterrey on <hostname>".
- `MONTERREY_DISCOVERY=false`: stop advertising. You can still connect by address.

The container uses **host networking** (`network_mode: host` in `compose.yaml`), because
multicast can't leave Docker's default bridge network. As a result, `MONTERREY_PORT` is the
port the server listens on directly, not a port mapping. The advertisement only covers real
LAN interfaces (not Docker, VPN or VM bridges). It's renewed when the machine's address
changes, and withdrawn when the server stops.

To check it from another machine:

```bash
avahi-browse -rt _monterrey._tcp          # Linux
dns-sd -B _monterrey._tcp                 # macOS
```

### Day to day

```bash
tools/deploy.sh status    # is it up, is setup done, how many books did the last scan index
make logs                 # follow the server log
make down                 # stop it (it otherwise restarts with Docker)
```

New, changed and removed books are picked up within seconds, and a full rescan runs every
`MONTERREY_SCAN_INTERVAL` (6 h), or as often as the library's own setting says (**Edit →
Advanced**). **Admin** lists unreadable files, with **Try again** for each.

**Admin → Tasks and log** shows when each scan, backup and clean-up last ran, how long it took and
when it runs next, and starts one now. It can also make every cover again, and the search index. Below
that are the last 1,000 lines of the server's log, to search or download. Passwords, tokens and keys
are taken out, but file names, usernames and addresses aren't: look through it before sharing it.

### Watching the server

- `/healthz` answers `ok` while the server runs. Docker's health check asks it.
- `/readyz` answers `ready` when the database can be read and the data folder written to, and 503
  with the reason when not. Point an uptime monitor at this one.
- `/metrics` has totals, free space and each task's last run in Prometheus' format. It's off until
  `MONTERREY_METRICS_TOKEN` is set (16 characters or more), and wants that token:

  ```yaml
  scrape_configs:
    - job_name: cafe
      authorization: { credentials: "<the token>" }
      static_configs: [{ targets: ["192.168.1.10:8080"] }]
  ```

### Readers and invites

**Admin → Readers → Invite someone** makes a link for one new reader. They choose their own username
and password, in a browser or with **I have an invite link** in the app and Monterrey Desktop. A
link works once, for as long as you choose (2 weeks, or up to 90 days), and is shown only when it's
made. Open invites are listed, and can be withdrawn. Links use the address you have Admin open at,
so open it at the address they will use.

For each reader, in the invite or later with **Change**, choose:

- **Libraries:** all of them, or only some.
- **Download books:** on for new readers. Without it, reading goes on in the browser and Monterrey
  Desktop, and comics open in the app, but no files are sent, over OPDS either. The app reads other
  books from a copy, so it can't open them. PDFs are the exception: browsers draw one from its file,
  so this hides the download but can't stop someone from saving it.
- **Add books:** off for new readers. They upload under **Account**, and need to see the
  **Uploads** library. Replacing and deleting books stay with admins.
- **Edit details and covers:** off for new readers. Hiding books and choosing sources stay with
  admins.
- **Age rating:** hides books rated for older readers everywhere: lists, search, series, OPDS and
  links to them. The rating comes from a comic's `ComicInfo.xml`, or from **Edit details → Age
  rating**, which takes names such as "Teen" and "MA15+", or an age, such as "12+". You also choose
  whether books without a rating are hidden, which they are at first, or shown.

Outside **Catalogs** follow these too: downloading, adding a book to **Uploads**, and the age limit.
Their books have no age rating, so an age limit hides catalogs unless books without a rating are
shown.

An admin may do and see everything, except libraries you leave out. Copies a reader has downloaded
stay on their device when you change any of this. Accounts from before these settings keep what they
had: they may download, and don't upload or edit.

### Two-factor sign-in

Anyone with a password can ask for a second step: under **Admin** (or **Account**), **Set up
two-factor sign-in** shows a QR code for an authenticator app. From then on, signing in on the web, in
the app and on the desktop asks for its code too. Ten recovery codes each work once instead.

- An OPDS catalog can't ask for a code, so those accounts use a catalog token there.
- Someone who loses both their phone and their codes needs an admin: **Admin → Readers → Turn off
  two-factor**.
- Codes depend on the time, so the server's clock has to be right.
- The database and its backups hold the secrets the codes are made from. Keep them private.

### Private shelves

Each reader can choose a PIN under **Private shelves** on the **Account** (or **Admin**) page, on the
desktop's **Server** page, or in the app under **Settings → Privacy**. **Make private** in a book's
menu, or a library's switch there, then keeps it out of what's listed until the lock is opened.

- Each browser and device is unlocked by itself. A browser and the desktop lock again after 30
  minutes without use, or when the server restarts; the app also after a minute in the background.
- The account's password opens the lock too, for a forgotten PIN. Someone who only uses single sign-on
  has no password: an admin can set one under **Admin → Readers**.
- OPDS catalogs and tokens for scripts never list private books.
- The home screen's Continue reading widget never shows a private book. One kept for offline in a browser
  is listed only while unlocked, which needs the server. The app can unlock offline.
- This hides books from someone looking at the screen. It isn't encryption: a private book still
  opens from a direct link in a browser that's signed in, and an admin can see its file.
- Apps and desktops from before this feature can't unlock, so they leave private books out. An old
  desktop also removes its cached copies of them.

### Single sign-on

People can sign in with an OpenID Connect provider, on the web, in the app and on the desktop.
Passwords go on working beside it.

1. At the provider, add an application (a "client") that is confidential and uses the authorization
   code flow. Its redirect address is your server's public address and `/api/auth/oidc/callback`,
   such as `https://books.example.com/api/auth/oidc/callback`. That one address covers the app and
   the desktop too.
2. Set these where the server gets its settings, and start it again. That's `.env` with Compose, or
   `/srv/monterrey/server.env` on the VPS and `~/monterrey/server.env` on the Pi, which have
   `MONTERREY_PUBLIC_URL` set already. `MONTERREY_OIDC_NAME` is what the button says.

   ```bash
   MONTERREY_PUBLIC_URL=https://books.example.com
   MONTERREY_OIDC_ISSUER=https://auth.example.com
   MONTERREY_OIDC_CLIENT_ID=cafe
   MONTERREY_OIDC_CLIENT_SECRET=…
   MONTERREY_OIDC_NAME=Authelia
   ```

3. Readers who have an account connect it once: sign in with the password at the public address, then
   **Admin** (or **Account**) **→ Connect**. An account is never matched by name alone.

Set `MONTERREY_OIDC_CREATE_READERS=true` to make a reader of anyone new the provider lets in. They
get what a new reader gets, never Admin, and have no password here until an admin sets one. Limit who
may use the application at the provider.

| Provider | `MONTERREY_OIDC_ISSUER` |
|---|---|
| Authelia | its address: `https://auth.example.com` |
| Authentik | with the application's slug and the last slash: `https://auth.example.com/application/o/cafe/` |
| Keycloak | with the realm: `https://auth.example.com/realms/home` |
| Pocket ID | its address: `https://id.example.com` |

The server itself must reach the provider at that address, with a certificate it trusts. If the button
leads to "The sign-in service didn't answer", **Admin → Tasks and log** says why. The second step is the
provider's to ask for: Cafe's own codes are only for passwords.

### Free comics and manga

**Manga** in the web app, and **Manga and comics** in the phone and tablet app, show comics that may
be kept and links to manga that publishers let anyone read free. Only this page makes the server
contact other sites unless you set up the ones in the next section, and only when someone opens it
or downloads from it: `peppercarrot.com`,
`archive.org` and AniList (for covers). They see the server's address, not the reader's. The rest of
the server works without the internet.

An admin can download the comics. They go into **Uploads**, so set `MONTERREY_UPLOADS_DIR` first.
Without it, the page shows them without a Download button.

### Details from online sources, and notices

Both are off until an admin sets them up under **Admin**.

- **Online sources:** Open Library, AniList and ComicVine can fill in a book's details. ComicVine
  needs your own key. Each receives the words you search for and the server's address, and nothing
  is applied until you've reviewed it. Files are never changed.
- **When books arrive:** the server can post to a webhook (JSON) or an
  [ntfy](https://ntfy.sh) topic. Both receive the titles, and anyone who knows a public ntfy topic's
  name can read it.

### Text from scanned PDFs

Scanned PDFs hold pictures of pages, so they can't be searched. An admin can open such a book in the
browser, choose **Page text**, then **Read the text**, and Tesseract on the server reads it. The text is kept in the database, shows in every app, and can be deleted there too. The
file is never changed, and nothing leaves the server. It uses one processor core and a few seconds a
page, and carries on after a restart.

The Docker image has Tesseract with English. For other languages, name them in `.env` and build
again with `make up`. Each adds 2 to 40 MB:

```bash
OCR_LANGUAGES=eng deu fra
```

The names are Tesseract's: `deu` German, `fra` French, `spa` Spanish, `ita` Italian, `jpn` Japanese,
`chi_sim` Simplified Chinese. Outside Compose, use `--build-arg OCR_LANGUAGES="eng deu fra"`. The Pi
and VPS scripts build with English only.

Without Docker, install Tesseract yourself. It's found in `PATH`, or set `MONTERREY_TESSERACT` to
the program.

### Kindle and FB2 books

The server turns MOBI, AZW, AZW3, PRC and FB2 books into EPUBs with Calibre's `ebook-convert`. The
original is never changed; the EPUBs are kept in `converted` in the data folder. Without Calibre, or
when a book is protected by DRM, **Admin → Libraries** lists the book with the reason.

The Docker image doesn't include Calibre, which is many times its size, and has no package manager
to add it with. Convert those books yourself and keep the EPUB beside the original, or run the server
without Docker on a machine with Calibre installed. It's found in `PATH`, or set
`MONTERREY_EBOOK_CONVERT` to the program.

### Send to Kindle

Readers who may download can email an EPUB or PDF to their own Kindle from the book's page. Mail goes
out through a server of yours, usually your email provider's:

1. Under **Admin → Send to Kindle**, fill in the mail server, its encryption and port (465 for TLS, 587
   for STARTTLS), your username and password, and the address books come from. Most providers want an
   *app password* here, made in the account's security settings. Cafe signs in to try it before saving.
2. Each reader presses **Send to Kindle** on a book's page and gives their Kindle's address once.
3. Each reader also adds your **Send from** address to the approved senders at Amazon, under **Manage
   Your Content and Devices → Preferences → Personal Document Settings**. Amazon drops books from
   anyone else without telling Cafe.

Cafe writes only to addresses at `kindle.com`. Amazon takes files of up to 50 MB by email, and some mail
servers take less. The password is kept in Cafe's database, and so in its backups. **Turn off** forgets it.

### Finished volumes to AniList

Readers can have Cafe keep their manga list on [AniList](https://anilist.co) up to date. Nothing is sent until all
three of these are done:

1. An admin makes a client at AniList, under **Settings → Developer**, with the redirect URL
   `https://anilist.co/api/v2/oauth/pin`, and enters its ID under **Admin → Finished volumes to AniList**.
   Cafe doesn't need the client's secret.
2. A reader opens AniList from **Account**, approves, and pastes the token it shows.
3. The reader presses **Send to AniList…** on a series' page, on the web, the desktop or in the app, and picks
   the series there.

The server then sends the number of the last whole volume and chapter that reader finished in that series,
beginning with what they had finished already, and whether they're reading or have completed it. It sends a
finished book after about a minute, wherever it was read. It only ever raises a number, and leaves series
marked completed or being reread as they are. Books on private shelves aren't sent. Searching sends the name searched for.

AniList's tokens last a year and can change nearly everything in the account they're from; there is no
narrower kind. They are kept in Cafe's database, and so in its backups. **Disconnect** forgets the token.

### Moving from Kavita

1. Add the folders Kavita uses as libraries here, and let them finish scanning. Books are matched by
   their file paths.
2. Stop Kavita and copy `kavita.db` from its config folder, so that the copy is complete.
3. In **Admin → Move from Kavita**, choose the copy. It shows what matches, and where each reader
   goes, before anything is written. New readers keep their age limit from Kavita.
4. Send each new reader their invite link. It works once, for 14 days; passwords can't be moved.

Doing it again adds only what is new.

Step 3 also lists the files that are in another series here than in Kavita. Nothing is renamed. If you
only want that list, look at it and choose **Cancel**. For this, `kavita.db` from the newest zip in
Kavita's `backups` folder is good enough, without stopping Kavita.

### Kavita beside Cafe

You don't need Kavita: Cafe reads the same books and comics. If you want both, `compose.yaml` can run
Kavita on the same books, which it can only read.

1. In `.env`, set `COMPOSE_PROFILES=kavita`, and your time zone in `TZ`. `KAVITA_PORT` changes its
   port from 5000. Then run `tools/deploy.sh server`. On its very first start Kavita stops once with
   an error about `appsettings-init.json`, and starts by itself a few seconds later.
2. Open `http://<server>:5000` straight away and create the admin account: whoever does it first is
   the admin.
3. Add a library for each folder under `/books`, with Kavita's type for it (Book, Manga or Comic).
   Kavita wants a folder for each series and leaves out files loose in a library's own folder.
   Folders mounted in `compose.override.yaml` need the same lines under `kavita:` there.
4. To turn off its usage reports, look for anonymous usage collection in its server settings.

**Reading it in Cafe.** Copy the OPDS URL from your user settings in Kavita (3rd Party Clients), and
add it under **Catalogs**. The key in that address works like a password: don't share it, and
delete it in Kavita's settings if it gets out. A key can have an end date.

**From outside your network.** Never open port 5000 to the internet. Put Kavita behind the same proxy
or tunnel as Cafe, with https and a host name of its own, and set that name as Kavita's Host Name so
that its catalog's links are right.

**Backups.** Kavita copies its database and settings to `./data/kavita/backups` every day and keeps 30
days of them. Cafe's own backups don't include them, so copy that folder off the machine too. To go
back to one:

```bash
docker compose stop kavita
rm -f data/kavita/kavita.db-wal data/kavita/kavita.db-shm
unzip -o data/kavita/backups/<file>.zip kavita.db appsettings.json -d data/kavita
docker compose start kavita
```

**Updating.** The version is pinned in `compose.yaml`, with its digest. Read Kavita's release notes,
choose **Backup Database** in its tasks, change both, and run `tools/deploy.sh server`. If it goes
wrong, put the old version back and restore the backup: a newer Kavita changes the database, and an
older one may not read it.

**Turning it off.** Run `docker compose stop kavita`, then take `COMPOSE_PROFILES` out of `.env`. Cafe
isn't affected.

### Backups

Everything worth keeping is in `./data/monterrey.db` (users, reading positions,
highlights, notes, collections). Covers and the page cache are rebuilt on demand.

The server backs the database up by itself: once at startup if the newest backup is older
than `MONTERREY_BACKUP_INTERVAL` (24 h), then every interval after that. Backups go to
`./data/backups/monterrey-<date>-<time>.db`, and the newest `MONTERREY_BACKUP_KEEP` (14) are
kept. **Admin → Server** shows the last backup, warns when one failed or is overdue, and has
**Back up now**. From a shell, while the server runs:

```bash
docker compose exec monterrey /app/monterrey backup
```

**Copies off the machine.** Backups sit on the same disk as the database, so keep copies somewhere
else for when that disk dies. `MONTERREY_BACKUP_COMMAND` runs after each backup, with `{file}` in it
replaced by the backup's path, which is in `MONTERREY_BACKUP_FILE` too:

- It runs inside the server's container, as its user, and without a shell: quotes and backslashes
  work, but `&&`, `|` and `$VARIABLES` don't. For more than one step, write a script, which needs an
  image or a machine with a shell.
- It gets the container's environment, except the server's own `MONTERREY_` settings.
- A backup made with `monterrey backup` is copied too, within ten minutes. If several were made
  meanwhile, only the newest is copied.
- If it fails, **Admin → Server** and **Admin → Tasks and log** say so with the end of what it printed,
  and the server tries again an hour later. **Start** in Tasks runs it at once. It's stopped
  after 6 hours.
- Old copies aren't removed there. Most storage can do that by age.

The image has no tools of its own to copy with. [rclone](https://rclone.org) is a single program that
reaches most cloud storage and other computers. Download it for the server's processor, make its
settings with `rclone config` (here a remote called `offsite`), and put both in place:

```bash
cp rclone data/rclone          # the program from rclone's download
cp ~/.config/rclone/rclone.conf data/rclone.conf
chmod 755 data/rclone && chmod 600 data/rclone.conf
```

```ini
# .env
MONTERREY_BACKUP_COMMAND=/data/rclone --config /data/rclone.conf copy {file} offsite:cafe-backups
```

To copy to another disk instead, mount it and use `/data/rclone copy {file} /mnt/other-disk`.

If you've added other servers under **Catalogs**, their addresses, keys and passwords are in the
database and its backups too, so keep every copy private, or encrypt it with rclone's `crypt`.

**Restoring.** Stop the server first; `restore` refuses to run while it's up. It checks the
backup before it touches anything, and keeps the database it replaces as
`monterrey.db.before-restore-<time>`:

```bash
make down
docker compose run --rm --no-deps monterrey restore /data/backups/monterrey-20261204-030000.db
tools/deploy.sh server
```

Restoring goes back to that moment. Accounts and reading lists made since are gone, though they're
still in the kept file. The app and the desktop notice the restore at their next sync. They read
everything again, and send back the newer places, highlights, notes, ratings and collections they
have. Changes that no device had synced, and time spent reading, aren't sent back. Deletions
aren't repeated, so what was deleted since the backup is there again.

On the VPS and the Pi, where the scripts start the container with `docker run`, the data
folder is `/srv/monterrey/data` on the VPS and `~/monterrey/data` on the Pi (tag
`monterrey:pi`, and `--user "$(id -u):$(id -g)"`):

```bash
docker exec monterrey /app/monterrey backup
docker stop monterrey
docker run --rm --user 65532:65532 -v /srv/monterrey/data:/data monterrey:vps restore /data/backups/<file>
docker start monterrey
```

**Other servers' catalogs.** The server fetches the catalogs an admin adds under **Catalogs**, so it
has to reach them. In Docker, `localhost` is the container itself: use the other machine's name or
address, or its service name on a shared Docker network. A catalog may be on your own network, but
its pages can't send the server to any other private address. Covers are kept in
`./data/cache/catalog-covers`, up to 200 MB, and comic pages read without downloading them in
`./data/cache/catalog-pages`, up to 500 MB.

**Disk space.** Resized comic pages are cached in `./data/cache/pages`, up to
`MONTERREY_PAGE_CACHE` (2 GB). When a disk has less than `MONTERREY_MIN_FREE` (1 GB) free,
uploads are refused, pages stop being cached, and **Admin → Server** says so.

## Installing from the browser and reading offline

Browsers let a page be installed and store books only over **https**, or on `localhost`. At a plain
`http://` address on your network, **Keep for offline** isn't offered. The Caddy and Cloudflare
Tunnel setups below have https already; on a home network, `tailscale serve` gives it too.

- **What is stored:** the books you keep, and Cafe's own pages. Nothing is stored until you keep a
  first book, and removing the last one removes it all. **Offline** in the menu lists them with
  their sizes.
- **What works without the server:** opening the kept books, your place, highlights, bookmarks,
  notes and saved words. They're sent when the server answers again, and the newest change wins.
  The rest of the library, search and the diary need the server.
- **Safari** can clear what a site stores after a week without a visit. Installing Cafe (Share →
  Add to Home Screen, or File → Add to Dock on a Mac) avoids that.
- **Signing out** sends what's waiting, then removes the kept books from that browser.
- A reverse proxy must not add its own caching to `/sw.js`, or browsers keep an old version.

## Security limits

- **Books can't run scripts.** The web and desktop readers show a book's text, pictures, styles and
  fonts only. The server sends a content security policy with every response, so a reverse proxy
  shouldn't replace that header.
- **Reverse proxies** must pass the original `Host` header, as Caddy and `cloudflared` do. If yours
  can't, set `MONTERREY_PUBLIC_URL`, or signing in from the browser may answer "this request came
  from another site".
- **Passwords:** 5 wrong ones a minute for an account from one address, and 30 for the address. Two
  are checked at once and others wait their turn.
- **Files:** a comic page over 128 MB, or over 100 megapixels where it has to be resized, isn't
  shown. An EPUB holding a chapter over 64 MB or another packed file over 256 MB isn't opened, and
  **Admin → Libraries** lists it with the reason.
- **Registration** (`MONTERREY_ALLOW_REGISTRATION`) is off unless you turn it on. New accounts see
  every library.

## Server on a VPS (for readers outside the LAN)

`tools/deploy-vps.sh` runs a second, separate server on a VPS, behind
[Caddy](https://caddyserver.com) with an automatic Let's Encrypt certificate. It uses an
`sslip.io` name (`203-0-113-10.sslip.io` resolves to `203.0.113.10`), so no DNS setup is needed.

| | |
|---|---|
| Server | <https://203-0-113-10.sslip.io>, containers `monterrey` and `caddy`, restart automatically |
| VPS | `root@203.0.113.10` (Ubuntu, Docker), everything in `/srv/monterrey` |
| Books | `/srv/monterrey/books` as "Library", plus **Uploads** (Admin → Libraries → upload EPUB/CBZ/PDF) |
| Accounts | `admin`, and readers made with `tools/deploy-vps.sh reader NAME`; passwords are in `vps.env` |

```bash
cp vps.env.example vps.env        # once: VPS_HOST and VPS_DOMAIN
tools/deploy-vps.sh server        # build on the VPS from the last commit and (re)start
tools/deploy-vps.sh books DIR     # copy EPUB/CBZ/PDF files from DIR into the library
tools/deploy-vps.sh reader NAME   # a reader account
tools/deploy-vps.sh status        # health and book counts
tools/deploy-vps.sh logs
```

The VPS builds the image itself from `git archive HEAD`, so uncommitted changes aren't
deployed. The server listens on `127.0.0.1:8080` only; Caddy is the only thing on ports 80
and 443. Discovery and self-registration are off.

Every request reaches the server from Caddy, so the script sets
`MONTERREY_TRUSTED_PROXIES=127.0.0.1,::1`. The server then takes each reader's address from
the `X-Forwarded-For` header Caddy adds, and the sign-in limits (5 wrong passwords a minute
per account and address, 30 per address) apply to each reader separately. Someone guessing
passwords locks out only themselves. Set the same variable for any other reverse proxy in
front of the server, and leave it empty when readers connect directly: it would let them
pick their own address.

## Server on a Raspberry Pi, through a Cloudflare Tunnel

`tools/deploy-pi.sh` runs the server on a Raspberry Pi at home, serving book folders that are
already on the Pi. Readers outside reach it through a
[Cloudflare Tunnel](https://developers.cloudflare.com/cloudflare-one/connections/connect-networks/):
the Pi connects out to Cloudflare, so no port is opened on the router and the home IP isn't
shown. Nothing is uploaded, and the library can be as big as the Pi's disk.

**What you need**
- A Raspberry Pi 4 or 5 with at least 2 GB of memory, running a 64-bit OS (Raspberry Pi OS or
  Ubuntu), with SSH key login. The image is built on the Pi, and the web build needs the memory.
- The books on a USB SSD or hard drive rather than the SD card, plus `PI_DIR` (database, covers
  and the resized-page cache) on the same drive if possible.
- A domain whose DNS is on Cloudflare (a free account is enough). Cloudflare's no-domain
  "quick tunnels" change address on every restart, so they don't suit this.
- Ethernet, if you can. Readers share your home upload bandwidth with everything else, torrents
  included.

**One-time setup**
1. `cp pi.env.example pi.env`, then set `PI_HOST` and `PI_LIBRARIES` (for example
   `Manga=/mnt/books/manga`). Paths with spaces are fine.
2. `tools/deploy-pi.sh setup` installs Docker on the Pi if it's missing (it asks for the Pi
   user's sudo password). Sign out and back in on the Pi afterwards.
3. `tools/deploy-pi.sh server` builds and starts the server on the Pi only, without a tunnel,
   and creates the admin account (its password goes in `pi.env`). `tools/deploy-pi.sh status`
   should list the libraries with their book counts.
4. In the Cloudflare dashboard, under **Zero Trust → Networks → Tunnels**, create a tunnel of type
   **Cloudflared**. Copy its token (the long string after `--token` in the install command) into
   `PI_TUNNEL_TOKEN`. Skip installing the connector: the script runs it in Docker.
5. In the same tunnel, add a **public hostname**, such as `books.example.com`, with service
   **HTTP** and URL `localhost:8080`. Put the hostname in `PI_DOMAIN`.
6. `tools/deploy-pi.sh server` again. This time it also starts `cloudflared` and waits until
   `https://$PI_DOMAIN` answers.
7. `tools/deploy-pi.sh reader NAME` creates your friend's account. Send them the address and
   the password (`PI_READER_NAME` in `pi.env`).

```bash
tools/deploy-pi.sh server        # build on the Pi from the last commit and (re)start
tools/deploy-pi.sh books DIR     # copy EPUB/CBZ/PDF files from here into the first library
tools/deploy-pi.sh reader NAME   # a reader account
tools/deploy-pi.sh status        # health and book counts
tools/deploy-pi.sh logs          # server log
tools/deploy-pi.sh tunnel-logs   # cloudflared log
```

**How it runs**
- **Containers:** `monterrey` and `cloudflared`, both with host networking and restarting
  automatically, including after the Pi reboots.
- **Server:** listens on `127.0.0.1:8080` only, so the tunnel is the only way in from
  outside. Discovery is off.
- **Sign-in limits:** `cloudflared` connects from localhost and passes each reader's address
  on in `X-Forwarded-For`, so `MONTERREY_TRUSTED_PROXIES=127.0.0.1,::1` counts readers
  separately, as on the VPS.
- **Files:** the server runs as the Pi user, so it can read your book folders, which are
  mounted read-only, and write `PI_DIR` without any `chown`.
- **New books:** books copied into a library folder appear within seconds.
- **Build cache:** a week's worth is kept, so rebuilds are quick without the disk slowly
  filling up.
- **Tunnel token:** it's a password for the tunnel. It's kept in `pi.env` here and in
  `PI_DIR/tunnel.env` on the Pi, both readable only by their owner.

**Limits of the free Cloudflare plan**
- **Uploads:** one request can be at most 100 MB. Uploads go in smaller parts, so bigger books work,
  up to the server's own limit of 512 MiB. For many big files, `tools/deploy-pi.sh books` or any file
  copy onto the Pi is quicker.
- **Reading and downloads:** these aren't affected. The reader fetches one comic page at a
  time, and downloads have no size limit.
- **Cloudflare's terms:** they don't want the free plan used mainly for serving large amounts
  of media. A few readers of a personal library is light use, but read the current terms if
  the audience grows.

## NAS boxes

Each template runs the published image with its data in one folder and the books read-only. Change
the paths, start it, then open `http://<NAS>:8080` to create the admin account and add libraries
from the folders under `/books`. Keep the data folder on an SSD if there is one. The image is
published with the first release; before that, build it and put its name in the template.

| NAS | Template | Runs as |
|---|---|---|
| Unraid 6.12 or later | [docker/unraid/cafe.xml](docker/unraid/cafe.xml) | `99:100` (`nobody:users`) |
| TrueNAS 24.10 or later | [docker/truenas.yaml](docker/truenas.yaml) | `568:568` (`apps`) |
| Synology DSM 7.2 or later | [docker/synology.yaml](docker/synology.yaml) | your user, `1026:100` for the first one made |

- **Unraid:** copy the file to `/boot/config/plugins/dockerMan/templates-user/my-cafe.xml` on the
  server. Then choose **Docker → Add Container** and pick **cafe** under **Template**.
- **TrueNAS:** make a dataset for the data and give the `apps` user Modify on it, and Read on the
  books. In **Apps → Discover Apps**, open the three-dot menu, choose **Install via YAML**, name it
  `cafe` and paste the file.
- **Synology:** make the data folder in File Station. In **Container Manager → Project → Create**,
  choose a folder, then **Create docker-compose.yml**, and paste the file.

The user in the template must be able to write the data folder and read the books. If the container
keeps restarting, that's the first thing to check; its log names the folder. For anything else that
runs Docker Compose, use [docker/compose.yaml](docker/compose.yaml).

### What a small machine needs

A 64-bit Intel or ARM processor and 1 GB of free memory run the server; a 2 GB Raspberry Pi 4 is the
smallest machine it's meant for. Building the image on the Pi needs the full 2 GB. With 10,000
comics, these are the limits it should stay within, and what it took in a container held to 2 GB of
memory and 1.3 cores of a 2.1 GHz server processor, chosen to stand in for a Pi 4:

| | Limit | Measured, 23 December 2026 |
|---|---|---|
| Memory while idle | 150 MB | 54 MB |
| Memory during the first scan | 400 MB | 162 MB |
| First scan of 10,000 comics | 30 minutes | 12 minutes |
| Home, opened in a browser | 1.5 s | 0.6 s |
| A comic opened in a browser, to its first pages | 2 s | 1.0 to 1.3 s |

The database, covers and one backup took 0.7 GB. Resized pages take up to another 2 GB
(`MONTERREY_PAGE_CACHE`). The comics were small made-up ones on a fast disk: big files on a slow
drive or a network share make the first scan longer. AVIF pages, and PDFs and scanned text, need
more processor time and memory than JPEG pages.

## iPad / iPhone

### One-time Mac setup

On the Mac (`192.168.1.20`):

1. Install **Xcode**, **Flutter** (`brew install --cask flutter`) and **CocoaPods** (`brew install cocoapods`).
2. Make Xcode the active toolchain. Flutter's build hooks need it, and the Command Line
   Tools alone are not enough:

   ```bash
   sudo xcode-select -s /Applications/Xcode.app/Contents/Developer
   ```

3. In **Xcode → Settings → Accounts**, sign in with your Apple ID. A free account gives you
   a "Personal Team", which is enough. `tools/deploy.sh devices` prints its team ID.
4. Turn on **Remote Login** (System Settings → General → Sharing) and add this machine's SSH key
   so `ssh you@mac true` works without a password:

   ```bash
   ssh-copy-id you@192.168.1.20
   ```

### One-time device setup

1. Connect the iPad to the Mac with a cable, unlock it and tap **Trust**. (After the first
   pairing, Xcode can also reach it over Wi-Fi: in **Window → Devices and Simulators**, tick
   **Connect via network**.)
2. On the iPad, turn on **Settings → Privacy & Security → Developer Mode** and restart when
   asked.

### Configure and deploy

1. Create `deploy.env` (gitignored) from the example:

   ```bash
   cp deploy.env.example deploy.env
   tools/deploy.sh devices   # prints device UDIDs and team IDs to paste into deploy.env
   ```

2. Once, install the build agent, so builds don't ask for your Mac password:

   ```bash
   tools/deploy.sh ios-setup
   ```

   macOS keeps the login keychain (which holds the signing key and your Apple ID session) locked
   for SSH logins, so a build over SSH would need your password every time. The agent is a
   LaunchAgent (`dev.monterrey.deploy`) that runs in your desktop session on the Mac, where the
   keychain is already unlocked. `tools/deploy.sh ios` drops a build request into
   `~/.monterrey-deploy/queue` on the Mac. The agent builds, signs and installs, and the script
   streams its log back. It works whenever you're logged in to the Mac, even with the screen
   locked. Logs are kept in `~/.monterrey-deploy/logs` (the last 20 builds).

3. Deploy:

   ```bash
   tools/deploy.sh ios
   ```

   It copies `app/` to the Mac, builds a release version, registers the device with your team if
   it's new, installs the app and launches it. Without the agent, it falls back to building over
   SSH and asks for your Mac password once, to unlock the keychain for that session.

4. **First install only:** iOS refuses to open apps from an untrusted developer. On the iPad,
   go to **Settings → General → VPN & Device Management**, tap your *Apple Development*
   profile and **Trust** it.

5. In the app, tap the server under **On this network** (iOS asks once for Local Network
   access; allow it). If it isn't listed, type the address **without** `http://`, for example
   `192.168.1.10:8080`.
   Then sign in with your Monterrey account.

### The 7-day limit

There's no paid Apple Developer account behind Cafe for now (decided 16 December 2026), so the app is
built again every week with a free one.

Apps signed with a free Personal Team stop opening after **7 days**. Run
`tools/deploy.sh ios` again to re-sign and reinstall. Downloads, positions and
settings are kept, because the app updates in place. A paid Apple Developer account
($99/year) makes the signature last a year. A free team can also have only **3 apps** installed on a device at
once.

### Measuring speed on a device

The app can log its own frame times, with no Mac attached. Use a release build, which is what
`tools/deploy.sh ios` installs, because a debug build is several times slower.

1. In the app, open **Settings** and hold **About Cafe** until it says that the log has started.
2. Use the app for a few minutes on what you want to measure: scroll the library, turn pages,
   change the text size.
3. Hold **About Cafe** again. The log stops and the share sheet offers `frame-times.csv`.

Every 10 seconds, and whenever you change screens, the log gets a line with the screen, the number
of frames, the median, 95th percentile and worst time in milliseconds, the share of frames within
16.7 ms (60 Hz) and 8.3 ms (120 Hz), the device's heat and the app's memory. Heat goes from 0
(normal) to 3 (critical), and is empty before Android 10. A page that keeps still draws no
frames, so it adds no lines.

For a closer look at one slow moment, use Xcode's Instruments on the Mac: **Product → Profile** with
the device connected, then **Animation Hitches** for frames, **Allocations** for memory or **Power
Profiler** for battery.

Use the same books each time: a long novel, a 500-page scan and a 300-page comic. The memory each
format should stay within is in [docs/app-memory.md](docs/app-memory.md).

## Android

Every release has an APK for each kind of processor; `arm64` suits most devices. Android installs a
newer one over an older one only if both have the same signature.

**The release key.** Releases are signed with the project's own key once two secrets are set on the
repository that builds them (`s4njee/cafe`). Until then, and in every other build, each APK has a
throwaway key. Make the key once:

```bash
keytool -genkeypair -keystore cafe-release.p12 -storetype PKCS12 -alias cafe \
  -keyalg RSA -keysize 4096 -validity 10000 -dname "CN=Cafe"
gh secret set ANDROID_KEYSTORE_BASE64 --repo s4njee/cafe < <(base64 -w0 cafe-release.p12)
gh secret set ANDROID_KEYSTORE_PASSWORD --repo s4njee/cafe
```

(On a Mac, `base64 -i cafe-release.p12` instead of `base64 -w0`.) Keep `cafe-release.p12` and its
password somewhere off GitHub as well. GitHub never shows a secret again, and without the key nobody can
update: everyone has to uninstall and start over.

**Moving to it from another build.** An app you built yourself, or a release from before the key, has
another signature, and Android refuses to update it ("App not installed" or
`INSTALL_FAILED_UPDATE_INCOMPATIBLE`):

1. Open the app while the server can be reached, and wait until **Settings** no longer says that changes are pending.
2. Uninstall it. This removes its downloads and sign-in. Places, notes and lists are on the server.
3. Install the new APK, sign in, and download the books you want offline again.

Books opened from the device without a server keep their places only in the app, so those are lost.

## Troubleshooting

| Symptom | Fix |
|---|---|
| `errSecInternalComponent` while signing | The keychain was locked for the session doing the build. Set up the build agent (`tools/deploy.sh ios-setup`), or enter your Mac password when the SSH fallback asks. If a dialog appears on the Mac asking whether `codesign` may use the key, choose **Always Allow**. |
| `The build agent did not pick up the request` | Nobody is logged in to the Mac's desktop (the agent runs in that session), or the agent isn't loaded: log in, or run `tools/deploy.sh ios-setup` again. Its own log is `~/.monterrey-deploy/agent.log` on the Mac. |
| `Bad state: No element` in `objective_c` `build.dart` | Xcode is not the active toolchain. Run `sudo xcode-select -s /Applications/Xcode.app/Contents/Developer` on the Mac. |
| `This provisioning profile cannot be installed on this device` | The device isn't in the team's profile. The script's `xcodebuild … -allowProvisioningDeviceRegistration` fixes this. Make sure the device is connected and unlocked while it runs. |
| `This device has reached the maximum number of installed apps using a free developer profile` | A free Personal Team can have at most 3 apps installed on a device. Delete one of the listed apps from the device (long-press → Remove App, or `xcrun devicectl device uninstall app --device <udid> <bundle-id>` on the Mac) and deploy again. |
| `Device … is not connected` | Plug in and unlock the iPad, then check `tools/deploy.sh devices`. |
| App won't open: "Untrusted Developer" | Trust the profile in **Settings → General → VPN & Device Management**. |
| Server isn't listed under **On this network** | The device must be on the same network, and multicast must not be blocked (some guest or mesh Wi-Fi networks isolate clients). On iOS, check **Settings → Privacy & Security → Local Network → Monterrey**. Check from a computer with `avahi-browse -rt _monterrey._tcp`. You can always type the address instead. |
| Port already in use after updating | With host networking, the server binds `MONTERREY_PORT` on the machine itself. Pick a free port in `.env` and redeploy. |
| App can't reach the server | The iPad must be on the same network. Check `tools/deploy.sh status`, and that the address has the port (`:8080`). Plain `http://` works only for LAN IP addresses and `.local` names. Use `https://` for anything else. |
| A book is missing | The server indexes EPUB, PDF, CBZ, CBR, CB7 and CBT. **Admin → Libraries** lists files that failed to open. |
