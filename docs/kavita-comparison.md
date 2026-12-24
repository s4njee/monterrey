# Measured beside Kavita

Cafe and [Kavita](https://www.kavitareader.com) on the same books, on the same machine, one at a time.
Who should pick which is in the [README](../README.md#cafe-or-kavita). Cafe's developers made these
measurements, on made-up books, so repeat them on your own if the choice matters to you.

## 24 December 2026

- **Cafe:** `main` at 4cc7c66 with this page's changes, which made books open sooner in the web reader.
- **Kavita:** 0.9.2, the image pinned in [compose.yaml](../compose.yaml), with its own settings, and
  nothing fetched from the internet about the books.
- **Books:** 1,000 comics of 20 JPEG pages (1600 x 2400, about 0.75 MB each) and 1,000 EPUBs of
  60,000 words, 16 GB in all.
- **Machine:** each server in a container held to 2 GB of memory and 2 cores of a 2.3 GHz server
  processor, on a fast disk. The browser was Chromium 159 on the same machine.

### The server

The middle of three runs, each with an empty data folder.

| | Cafe | Kavita |
|---|---|---|
| First scan, comics: all listed | 2.1 s | 6.6 s |
| First scan, comics: finished | 50 s | 70 s |
| First scan, comics: processor time | 96 s | 76 s |
| First scan, comics: most memory held | 147 MB | 643 MB |
| Scan again, comics, nothing changed: processor time | 0.05 s | 0.33 s |
| First scan, EPUBs: all listed | 2.2 s | 6.3 s |
| First scan, EPUBs: finished | 109 s | 56 s |
| First scan, EPUBs: processor time | 3.3 min | 77 s |
| First scan, EPUBs: most memory held | 66 MB | 501 MB |
| Scan again, EPUBs, nothing changed: processor time | 0.06 s | 0.29 s |
| Memory held, a minute after the scans | 47 MB | 443 MB |
| Memory held, a minute after a restart | 92 MB | 272 MB |
| Its own data on disk | 1040 MB | 556 MB |

- **Finished** means that the server had gone quiet, by the same rule for both. All the books are
  listed long before that, while covers and text are still being read.
- **Cafe takes twice as long over EPUBs.** It reads each book whole, so that a search finds words
  inside every book, which Kavita's search doesn't. It uses more processor time for comics as well,
  though it finishes sooner.
- **Cafe keeps twice as much on disk**, for that same search. The covers take about the same in both.
- **Scanning again** took both about half a second. Kavita sometimes waited 10 to 20 seconds before it
  started, so the table has the work instead.
- **Memory** leaves out files that the system keeps cached, which it gives back when it's short.

### Reading, on the same machine

The middle of three visits, of ten books opened, or of 45 pages turned. The time runs until every
cover on the screen, the page or the text is there.

| | Cafe | Kavita |
|---|---|---|
| Home, on a first visit | 202 ms | 638 ms |
| Home, visited before | 121 ms | 377 ms |
| The comics library, by series | 112 ms | 446 ms |
| A comic, opened for the first time | 317 ms | 317 ms |
| The same comic again | 62 ms | 319 ms |
| An EPUB, opened for the first time | 160 ms | 334 ms |
| A comic page turned, one a second | the next frame | the next frame |
| A comic page turned, as fast as it goes | the next frame | 31 ms |
| The slowest tenth of those took at least | 245 ms | 37 ms |
| Downloaded for Home, on a first visit | 2317 KB | 3744 KB |
| Downloaded for each comic page | 254 KB | 797 KB |

- Cafe makes pages the size of the screen, and Kavita sends the file's own. That's less to download,
  but a page that Cafe hasn't made yet has to wait for it. When pages are turned faster than anyone
  reads, on a fast network, one in ten takes Cafe a quarter of a second, and Kavita is steadier.

### Reading, over 25 Mbit/s and 30 ms away

The same, as if reading at home from a server somewhere else, or the other way round.

| | Cafe | Kavita |
|---|---|---|
| Home, on a first visit | 740 ms | 2.3 s |
| Home, visited before | 216 ms | 512 ms |
| The comics library, by series | 227 ms | 706 ms |
| A comic, opened for the first time | 701 ms | 2.7 s |
| The same comic again | 245 ms | 2.8 s |
| An EPUB, opened for the first time | 385 ms | 709 ms |
| A comic page turned, one a second | the next frame | the next frame |
| A comic page turned, as fast as it goes | 25 ms | 31 ms |
| The slowest tenth of those took at least | 195 ms | 872 ms |
| Downloaded for Home, on a first visit | 2775 KB | 4006 KB |
| Downloaded for each comic page | 251 KB | 801 KB |

## What it doesn't show

- A real library, with its mix of old scans, PDFs, CBR files and odd covers.
- A Raspberry Pi or a NAS, a spinning disk, or books on a network share.
- Phones, Safari and Firefox. Cafe's apps aren't compared, since Kavita has none of its own.
- Several people reading at once.

## Repeating it

Do this for each release, with Kavita's newest version, and put the new tables above the old ones.
When one server's lead changes, change the README too. It needs Linux, Docker, Python with Pillow,
Node, Chrome or Chromium, and 20 GB of free disk. It takes about 45 minutes, on a machine that does
nothing else meanwhile.

```bash
python3 -I tools/kavita-comparison/make_library.py /somewhere/library
docker build -f docker/Dockerfile -t cafe-compare .
(cd web && npm ci)
sudo --preserve-env=CHROME,WORK node tools/kavita-comparison/compare.mjs /somewhere/library
```

As root it can empty the system's file cache before each scan. `WORK` is a folder for the servers'
data, instead of the system's temporary one. The script's first lines have the rest. It starts its own
containers and removes them. It waits for as many books as there are files, and for the heading
"Chapter 1", so it works on the made-up books only.
