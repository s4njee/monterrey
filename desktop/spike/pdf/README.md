# Desktop PDF spike

## Decisions for S2

1. Use PDF.js `PDFDataRangeTransport` for local books. The desktop platform adapter can fetch ranges from `/api/books/{id}/file` over the existing `monterrey://localhost` scheme. Pass the file size from the indexed book, validate `206` and the returned byte bounds, and abort pending fetches when loading or reading is cancelled. Resolve book IDs against the local library in Rust and cap each native read at 1 MiB. Keep the existing URL loader on the server-backed web app. PDF.js only enables its built-in URL range loader for HTTP(S), and the same URL loader read the entire large fixture on the desktop scheme.
2. Inspect PDFs with the bundled PDF.js worker. Queue PDF metadata work after local file registration so scanning stays responsive. Use a single background inspector with bounded document work, prioritize a PDF the user is opening, and cache results by the existing fingerprint. Take page count, title, outline, and viewport dimensions from the same parser that draws the pages. Apply filename fallback to missing titles. Store the metadata before returning reader detail, or give the UI a clear loading and retry state. Map nested outline destinations to the existing `publication.pdf#page=N` contract as part of the planned outline work. The Rust comparison explains the trade-off below.
3. Serve PDF.js assets from the embedded bundle. The Linux scheme handler now checks that generated static assets exist before calling Tauri’s resolver, which otherwise returns `index.html` for a missing asset. It also sets the PDF asset MIME types explicitly. The probe verifies a real module worker, a compiled WASM payload, representative CMap, font, and ICC payloads, and 404 responses for missing worker and WASM assets. It rasterizes an image-only JPEG 2000 scan through PDF.js.

The spike uses a compile-time `pdf-spike` feature and fixed fixture IDs. The fixture routes and probe HTML are only built for the experiment. The local reader now uses the same range transport and worker through the library API.

## Packaged Linux check

The probe was installed from a release `.deb` on Ubuntu 22.04 with WebKitGTK **2.50.4**, Xvfb, and software rendering. Each run used a fresh app profile in a container with `--network none`, without a Monterrey server or a PDF utility. These results apply to the updated WebKitGTK package tested on the oldest Linux distribution in the package build plan. File-manager checks and additional operating systems remain release work.

The large fixture is a 53,107,423-byte, 48-page image PDF. Page dictionaries and drawing commands precede the image streams. A trial with page dictionaries interleaved among the images exceeded the fixture’s seek-byte target. Reads remain bounded per request, while the total depends on the document’s object layout. A delayed read exercises close during an in-flight request. The native handler can finish the current chunk after the webview cancels its fetch.

All three runs passed. Times are medians from the start of PDF.js loading to a drawn canvas, with desktop launch excluded. Last-page bytes are cumulative and RSS is the sum for the app and its WebKit child processes after the first render. Cases run sequentially in each process, so RSS includes any retained memory from earlier cases.

| Case | First page | Bytes through first page | Last-page jump | Bytes through last page | RSS after first render |
|---|---:|---:|---:|---:|---:|
| `field-guide.pdf`, explicit ranges | 73 ms | 23,785 | 17 ms | 23,785 | 442 MiB |
| JPEG 2000 scan, explicit ranges | 172 ms | 10,560 | — | — | 514 MiB |
| Large PDF, explicit ranges | 113 ms | 2,775,775 | 30 ms | 3,824,351 | 612 MiB |
| Large PDF, default URL loader | 356 ms | 53,107,423 | 15 ms | 53,107,423 | 687 MiB |

The first and last byte probes returned the expected `206` responses and bytes. Invalid, reversed, and oversized ranges returned `416`, and an unknown book ID returned `404`. Destroying the loading task cancelled the webview transport in 1 ms on each run. The one native 1 MiB read already in flight completed, and no document resolved after close.

The spike binary and `.deb` were 12.15 MB and 8.33 MB. A separate standard build without the probe feature was 12.12 MB and 8.31 MB and launched offline. Both are under the 20 MB cap.

## Rust metadata comparison

`lopdf` 0.46.0 with default features disabled was tested as a standalone stripped Rust binary. This candidate measured 1,061,464 bytes as a separate executable. Both of its tested entry points read all 53,107,423 bytes of the large fixture. The Info-only path obtained title and page count in 17 ms at 66 MiB peak RSS. It omits geometry and outline. The full-document path returned geometry and outline in 34 ms at 117 MiB peak RSS. It returned the same guide title, seven outline items, and 960 × 800 effective points on the rotated and cropped page as PDF.js. These are single host runs with fixtures already on disk. Native process peak RSS and the summed app-plus-webview snapshots measure different things.

The PDF.js path reuses the shipped parser and can avoid loading image streams when reading page geometry. The batch probe exercised inspection on registered fixture IDs before rendering any pages. One worker was reused across the three documents. It read 1,727,199 bytes of the large PDF and returned all 48 page dimensions in 15 ms median, including document open and close with the worker already running. The webview dispatched 20–22 timer callbacks during each three-document batch.

## Local reader smoke test

The S2 smoke test installs a release `.deb` and runs the normal reader with networking disabled.
It opens the field guide from the command line, scans a folder of valid and rejected PDFs, and
renders a rotated JPEG 2000 scan. It also checks the page layout controls, zoom, page position
after restarting Monterrey, and the library link after removing an open PDF. It uses the same
Ubuntu 22.04 runner and supports the test build below. To run only this test, the regular web
build is sufficient with the Rust `pdf-spike` feature enabled.

```bash
bash desktop/spike/pdf/run-linux.sh desktop/target/pdf-spike/pdf-spike.deb reader
```

The locked fixture is a one-page PDF generated with pypdf. Its user password is `fixture`.

## Publication isolation smoke test

Build the same `pdf-spike` test package used by the PDF reader smoke test and pass `publication`
to its runner. It installs the `.deb` in the offline WebKitGTK container and opens two synthetic EPUBs.

```bash
bash desktop/spike/pdf/run-linux.sh /path/to/Monterrey_0.1.0_amd64.deb publication
```

The test checks response policies and frame restrictions, loads the open book's stylesheet, image
and bundled font, and saves and renders a text highlight. It verifies that WebKit blocks requests
for app endpoints, other publications, local files and remote sites. The runner exits successfully
after it observes `PUBLICATION_SMOKE_OK`.

## Reproduce

From the repository root, use the `monterrey-linux-build:22.04` builder image defined in the Linux packaging script. Use a separate target directory to keep standard bundles apart from the probe. [Linux package builder](../../tools/linux-packages.sh)

```bash
npm --prefix web run build -- --mode pdf-spike
mkdir -p desktop/target/pdf-spike
docker run --rm --user "$(id -u):$(id -g)" -e HOME=/tmp \
  -e CARGO_HOME=/cache/cargo -e CARGO_TARGET_DIR=/cache/pdf-spike-target \
  -v "$HOME/.cache/monterrey-tmp/linux-packages:/cache" -v "$PWD:/src" \
  -w /src/desktop/app monterrey-linux-build:22.04 \
  cargo tauri build --ci --bundles deb --features pdf-spike \
  --config '{"build":{"beforeBuildCommand":""}}'
cp "$HOME/.cache/monterrey-tmp/linux-packages/pdf-spike-target/release/bundle/deb/Monterrey_0.1.0_amd64.deb" \
  desktop/target/pdf-spike/pdf-spike.deb
bash desktop/spike/pdf/run-linux.sh desktop/target/pdf-spike/pdf-spike.deb
npm --prefix web run build
```

The runner needs Python with Pillow and JPEG 2000 support. To reproduce the Rust comparison, generate the same fixtures and run the comparison using the host Cargo toolchain.

```bash
python3 desktop/spike/pdf/fixtures.py desktop/target/pdf-spike/fixtures
bash desktop/spike/pdf/compare-metadata.sh desktop/target/pdf-spike/fixtures/*.pdf
```
