# ADR 0006: Books in S3-compatible object storage

- **Status:** Proposed (December 2026). Nothing is built yet.
- **Related:** ADR 0003 (server core), deploy.md "Server on a VPS", backlog R5.4 (CBR)

## Context

The VPS has one 25 GB disk. 27 uploaded comic volumes already take 13 GB of it, and
Docker images and build cache take most of the rest. When the disk filled up, image builds
failed. A full disk also stops SQLite from saving reading progress. Disk on a VPS is the
expensive way to store a growing library. Object storage costs a fraction as much per GB,
has no fixed size, and lets the server move to another machine without copying the books.

What has to move is the **book files**, from both configured libraries and Uploads. Everything
else is small and stays on local disk:

| Data | Size today | Where it lives |
|---|---|---|
| Book files | 13 GB, growing | **Bucket** |
| `monterrey.db` (accounts, progress, highlights) | 4 MB | Local disk; backed up to the bucket later (see "Later") |
| Covers | 3.5 MB | Local disk |
| Resized comic pages (`cache/pages`) | 87 MB, grows with reading | Local disk, with a size cap (new) |

### Where the server touches book files today

All of it assumes a local path:

- **Scanner** (`library/scanner.go`): `filepath.WalkDir` over each library root, then size and
  mtime to skip unchanged files. **Watcher** (`library/watcher.go`): fsnotify for
  near-instant pickup.
- **Fingerprint** (`library/extract.go`): size plus the first and last 64 KiB.
- **EPUB** (`rwpm/rwpm.go`): Readium go-toolkit `asset.File(url)`. Publications are cached
  open (`rwpm.NewCache(16)`).
- **Comics** (`comics/comics.go`): `zip.OpenReader(file)` in `Open`, and again on **every page
  request** in `ReadEntry`.
- **Downloads** (`httpapi/books.go` `file`): `os.Open` + `http.ServeContent`, with Range support,
  for the apps' offline copies.
- **Uploads** (`library/upload.go`): stage in a hidden folder inside the Uploads root, check
  and extract, then `os.Link` to publish atomically (fails if the name is taken).

## Options

1. **Mount the bucket as a folder** (rclone mount or mountpoint-s3) and change no code.
   - fsnotify doesn't work on the mount, so new books only appear on the periodic scan.
   - A FUSE mount inside the distroless container needs extra privileges, so the mount runs
     on the host and is bind-mounted in.
   - Each cold open is a chain of small reads. `zip.OpenReader` on every comic page multiplies
     that, so rclone's VFS cache (on the same small disk) is needed to make it usable.
   - Uploads go through the mount. `os.Link` isn't supported there, so the atomic publish
     step fails.
2. **Native S3 storage in the server** behind a small storage interface, with a folder
   implementation and an S3 implementation. **Recommended.**
   - Readium go-toolkit already reads EPUBs straight from S3 (`asset.S3`, `archive_s3.go`),
     with byte-range requests and caching of small entries. `aws-sdk-go-v2` is already in
     `go.mod` through it.
   - Comics are plain ZIPs. Go's `archive/zip` reads from any `io.ReaderAt`, so a ranged
     S3 reader is all they need.

Option 1 works as a stop-gap if the disk fills before option 2 is built, as long as uploads
are done with `rclone copy` rather than through the web page.

## Decision (proposed)

### Configuration

Each library is a folder or a bucket prefix. They can be mixed.

```
MONTERREY_LIBRARIES=Library=s3://monterrey-books/library
MONTERREY_UPLOADS_DIR=s3://monterrey-books/uploads
```

Credentials and endpoint use the AWS SDK's standard variables, so any S3-compatible service
works without settings of our own:

```
AWS_ACCESS_KEY_ID=…
AWS_SECRET_ACCESS_KEY=…
AWS_REGION=auto                                     # or the bucket's region
AWS_ENDPOINT_URL_S3=https://<account>.r2.cloudflarestorage.com   # omit for AWS
```

The keys go in `vps.env`, like the admin password, and are passed to the container by
`tools/deploy-vps.sh`. They should be scoped to this one bucket (read, write, list, delete).
The bucket stays private: every read goes through the server or a short-lived signed URL.

### Storage interface (`internal/storage`)

```go
type Object struct {
	Key     string // slash-separated, relative to the library root
	Size    int64
	ModTime time.Time
	ETag    string // "" for folders
}

type File interface {
	io.ReaderAt
	io.ReadSeeker
	io.Closer
	Size() int64
}

type Store interface {
	Walk(ctx context.Context, fn func(Object) error) error
	Stat(ctx context.Context, key string) (Object, error)
	Open(ctx context.Context, key string) (File, error)
	// Create publishes r under key and fails with fs.ErrExist if the key is taken.
	Create(ctx context.Context, key string, r io.Reader, size int64) error
	Remove(ctx context.Context, key string) error
	// DownloadURL is a short-lived signed URL, or "" when the store can't make one (folders).
	DownloadURL(ctx context.Context, key string, name string) (string, error)
}
```

- **`dirStore`**: today's behaviour on an `os.Root`. Stat and Walk come from the OS; Create
  writes to a hidden temp file and `os.Link`s it into place, as now. The fsnotify watcher stays
  folder-only.
- **`s3Store`**: `ListObjectsV2` for Walk, `HeadObject` for Stat, ranged `GetObject` for Open,
  and multipart upload for Create.
  - **Create** sends `If-None-Match: *`, which AWS S3 and R2 both honour. Services that don't
    support it fall back to `HeadObject` under the scanner's existing per-library lock. That
    lock already serialises uploads.
  - **Open** returns a reader with a small block cache: 256 KiB blocks, about 16 per open file.
    `archive/zip` makes many small reads near the end of the file (the central directory), and
    without the cache each read would be its own request.
  - **Skipped:** keys under a `.` segment, matching how hidden files are skipped today.

### Changes by area

- **Scanner.** It walks `Store.Walk` instead of the filesystem. The skip test stays size plus
  modification time: S3's `LastModified` changes on every overwrite, so it works the same way.
  - **Moved books keep their reading state.** Moving a library from a folder to a bucket gives
    every file a new mtime, so each is re-extracted once. The fingerprint is unchanged, though,
    so each book keeps its id, progress and highlights (the existing move handling).
  - **New books appear on the next scan.** A bucket can't be watched, so the default
    `MONTERREY_SCAN_INTERVAL` for S3 libraries drops from 6 h to 15 min. Uploads through the
    web page are indexed immediately, as now, and **Admin → Scan now** still works.
  - **Scans are cheap.** A scan of an unchanged library is one LIST request per 1,000 books.
- **Fingerprint.** It takes a `File` and reads the two 64 KiB ranges with `ReadAt`. That's
  two requests per new or changed book.
- **EPUB.** `rwpm.Open` takes a `storage.Object` plus a store. For S3 it uses
  `asset.S3WithMediaType(client, s3://bucket/key, epub)`; for folders it keeps `asset.File`.
  The existing cache of 16 open publications means a book's central directory is read once,
  not once per chapter.
- **Comics.** `comics.Open` and `ReadEntry` take a `storage.File` and use
  `zip.NewReader(file, size)`.
  - A new cache of open archives (8 entries, keyed by book id and fingerprint) stops each
    page request from re-reading the central directory.
  - A turned page then costs one ranged GET for that image, or nothing once the resized page
    is in `cache/pages`.
  - Page prefetch (2 back, 4 ahead) already exists, so a GET's latency (tens of ms in the same
    region) is hidden behind reading.
- **Resized page cache.** This gets a cap, `MONTERREY_PAGE_CACHE`, default 2 GB. When it's over
  the cap, the server deletes the least recently read books' folders. Without a cap, the
  cache would slowly fill the disk the bucket was meant to free.
- **Downloads** (`GET /api/books/{id}/file`, for offline copies in the apps). For S3 the server
  answers `302` to a signed URL valid for 10 minutes, with `Content-Disposition` set. The bytes
  then go from the bucket to the device without passing through the VPS. The apps' HTTP
  clients already follow redirects. Folders keep `ServeContent`.
- **Uploads.** These stream to a temp file in `DATA_DIR/tmp`, as they do now in the Uploads
  folder. After the checks and extraction, the server does `Store.Create`, indexes the book
  and deletes the temp file.
  - **Disk use:** the VPS needs room for one upload at a time (512 MB at most), not the
    library.
  - **Bandwidth:** the web upload still passes through the VPS, which is fine for uploads.
    A presigned browser-to-bucket upload is possible later, but it needs CORS on the bucket
    and is not part of this decision.

### Which S3

Reading a book downloads it, so **egress pricing matters more than storage pricing**. The
design works with any S3-compatible service. When choosing one, check current prices:

- **Cloudflare R2:** no egress fees, and a free tier that covers a small library. The likely
  best fit.
- **Backblaze B2:** cheap storage, with free egress up to a multiple of what's stored.
- **AWS S3:** egress is charged beyond a monthly allowance. Fine if usage stays small, but the
  costliest of the three for a reading server.
- **Hetzner, OVH and similar:** reasonable if the VPS is with the same provider, because traffic
  inside one provider is fast and often free.

Put the bucket in the region nearest the VPS. Each comic page that isn't cached and each EPUB
open waits on a round trip to the bucket.

## Consequences

- The disk only needs to hold the database, covers, the capped page cache and one upload.
  The library can grow without resizing the VPS, and moving to a new VPS means copying a 4 MB
  database (or restoring it from the bucket).
- Opening a book is slower the first time: a few round trips to the bucket instead of local
  reads. Turning pages isn't, thanks to the archive cache, prefetch and the resized page cache.
- New files added to the bucket directly (not through Upload) take up to 15 minutes to appear.
- The S3 code is covered by tests against an in-process fake S3 (`gofakes3`), so the suite
  still needs no network. `httpapi` tests run once per backend.
- **CBR (backlog R5.4).** RAR has no central directory at the end, and reading a page means
  walking the archive from the start. Over S3 that means caching each RAR whole on local disk
  while it's open, or converting it to CBZ on upload. That's decided with R5.4, not here.

## Plan

| Step | What | Size |
|---|---|---|
| 1 | `internal/storage` with `dirStore`; scanner, fingerprint, EPUB, comics, downloads and uploads use it. No change in behaviour; the existing tests prove it. | M |
| 2 | `s3Store` with the block-cached ranged reader, `s3://` library config, and tests on `gofakes3` for both backends. | M |
| 3 | Open-archive cache for comics; cap on the resized page cache. | S |
| 4 | Signed-URL downloads. | S |
| 5 | VPS: create the bucket and a scoped key, put them in `vps.env`, `rclone copy` the 13 GB of uploads into `s3://…/uploads`, switch `MONTERREY_UPLOADS_DIR`, check that every book kept its id, then delete the local copies. | S |

Steps 1 and 3 are worth doing even without S3: the archive cache makes comic pages faster
on local disk too, and the cap stops the page cache from growing without limit.

## Later

- Back up `monterrey.db` to the same bucket (Litestream, or a nightly `VACUUM INTO` plus an
  upload). Then the VPS holds nothing that can't be rebuilt.
- Presigned browser-to-bucket uploads, for large uploads over slow links.
