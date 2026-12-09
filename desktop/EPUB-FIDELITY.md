# EPUB fidelity on Linux

On December 5, 2026, the desktop app and the signed-in HTTP web reader passed the
same four screenshot scenarios on WebKitGTK 2.50.4 (Ubuntu 22.04, installed `.deb`)
and 2.54.4 (CachyOS, native debug build). Both surfaces used the same synthetic books
on each run. The probes checked the painted SVGs, MathML fraction layout, Arabic with
embedded left-to-right digits, vertical Japanese ruby, a cross-spine footnote, and
the proportions and caption placement of a fixed-layout cover. The readers can use
different outer margins. The comparison checks authored content and geometry, not
identical chrome or antialiasing.

A separate local check sampled Chapter 2 of *Fundamentals of Computer Graphics*
on WebKitGTK 2.54.4. The desktop and web readers showed the same native MathML
fraction and the same selected figure at matching dimensions. The licensed EPUB
and its screenshots are not included in the fixture set.

The comparison exposed two failures in the web reader. The navigator was upgrading
same-origin HTTP book resources to HTTPS. After that was corrected, WebKit still
omitted the web session cookie for some subresources in the EPUB blob frame. The web
reader now fetches scoped book artwork and styles with its existing authenticated
session before rendering. Imported stylesheets and local CSS image/font references
are handled without changing the session cookie policy or publication locators.

## Reproduce

Build the web app, the server binary, and the desktop app from the same checkout.
For the Ubuntu comparison, use the release `.deb` and the cached
`monterrey-linux-build:22.04` and `monterrey-orca-linux:22.04` images from the
Linux package and Orca tests. A local native run needs the WebKitGTK development
headers and Xvfb. The Ubuntu container needs a font with Japanese glyphs. Pass a
local CJK font as `FIDELITY_CJK_FONT` if it is not already installed there.

```bash
npm --prefix web run build
(cd server && CGO_ENABLED=0 go build -o /tmp/monterrey-fidelity-server ./cmd/monterrey)
bash desktop/tools/epub-fidelity-linux.sh \
  desktop/target/packages/Monterrey_0.1.0_amd64.deb \
  /tmp/monterrey-fidelity-server web/dist /tmp/monterrey-fidelity-jammy
```

Substitute an executable for the `.deb` to use the host WebKitGTK. Each run writes
eight PNGs and a `results.ndjson` record. Its isolated loopback server imports only
the two checked-in synthetic test books.

The matrix does not certify arbitrary EPUB scripting, macOS, Windows, or the
physical iPad locator check. Native MathML is supported for the measured cases.
Desktop EPUB scripting remains disabled by design.
