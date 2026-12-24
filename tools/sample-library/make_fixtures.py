"""Generates edge-case EPUBs and CBZs for the sample library.

Usage: python3 -I make_fixtures.py DEST
       python3 -I make_fixtures.py --scripted FILE.epub   (one book, for web/e2e/book-policy.mjs)

Writes into DEST/Books and DEST/Comics:
  epub2-ncx-only.epub     EPUB 2 with only an NCX table of contents
  rtl-arabic.epub         EPUB 3, right-to-left page progression
  no-cover.epub           EPUB 3 without any cover image
  sections-one-file.epub  contents entries pointing at #sections inside one chapter file
  corrupt.epub            truncated zip (scanner must record an error, not crash)
  picture-book.epub       fixed layout (pre-paginated), 600x800 pages, a cover alone then spreads
  manga-fixed-layout.epub fixed layout, right to left
  Comics/Sample Series/Sample Series 001.cbz   ComicInfo.xml, mixed jpg/png/webp, a double-page spread
  Comics/Sample Series/Sample Series 002.cbz   nested folders, natural sort (2 < 10), __MACOSX junk, no ComicInfo
  Comics/manga-rtl.cbz    ComicInfo Manga=YesAndRightToLeft
  field-guide.pdf         PDF with an Info dictionary, a nested outline, a drawn cover and text pages
  untitled.pdf            PDF with a word processor's title, no outline, a landscape page
  textbook-features.epub  a textbook's hard parts (PR-10, PR-13). Look for: the PNG figure opens
                          full screen on a tap and closing keeps the page; the SVG figure and its
                          caption render; the 14-column table and the long code line (today they
                          break up on a tablet); inline and display MathML; a bordered sidebar
  poetry.epub             long lines that wrap, set-in lines, gaps inside a line
  footnotes-epub2.epub    EPUB 2 notes: plain links, no markup that says "note"
  vertical-japanese.epub  vertical text, right to left, with ruby
  greek-and-cyrillic.epub polytonic and modern Greek, Russian, Serbian and Bulgarian
  undeclared-rtl.epub     Hebrew, with nothing that says its pages go right to left
  two-column.pdf          a paper in two columns
  scanned.pdf             pages that are only pictures, a little crooked
  Comics/webtoon.cbz           one long strip cut into tall pictures
  Comics/manga-spreads.cbz     right to left, with double pages as one picture and as two
  Comics/stored.cb7            a 7-Zip comic

README.md beside this file says what to look for in each.

  sound-and-film.epub     recorded narration (B15.6; a tone of its own for each sentence, silence between
                          them) in two chapters, then a chapter with a sound, a film and a missing sound

Books/Fixtures/Broken and Comics/Broken hold files no reader can open (backlog-v1.md L7.2).
A scan must list each with a reason and carry on; every client must show a message:
  empty.epub              zero bytes
  cut-short.pdf           the first half of field-guide.pdf
  wrong-extension.epub    a PNG image named .epub
  drm-protected.epub      Adobe DRM: encryption.xml for every chapter, rights.xml, scrambled text
  password.pdf            needs a password to open (desktop/spike/pdf/testdata/locked.pdf)
  Comics/Broken/no-images.cbz   a ComicInfo.xml and a text file, no pages
  Comics/Broken/wide-page.cbz   readable, but page 2 is 20,000 x 1,200 pixels

Requires Pillow (`python3 -m pip install pillow`) to draw comic pages.
"""

import io
import itertools
import math
import os
import shutil
import sys
import wave
import zipfile
import zlib
from datetime import datetime, timezone

try:
    from PIL import Image, ImageDraw, ImageFont  # type: ignore
except ImportError:  # pragma: no cover
    sys.exit("make_fixtures.py needs Pillow: python3 -m pip install pillow")

PAGE_COLORS = ["#F5EEE1", "#E6D2AE", "#C98A5C", "#7D8A5A", "#2F4A52", "#8C2F2A", "#4A3A5A", "#D78A4F"]


# ---------------------------------------------------------------------------
# EPUB helpers


def _write_epub(path, files, *, mimetype_first=True):
    """files: list of (name, bytes|str). Writes mimetype uncompressed first, per OCF."""
    with zipfile.ZipFile(path, "w") as z:
        if mimetype_first:
            z.writestr(zipfile.ZipInfo("mimetype"), "application/epub+zip", compress_type=zipfile.ZIP_STORED)
        for name, data in files:
            # Sound and film are packed already.
            how = zipfile.ZIP_STORED if name.endswith((".mp4", ".wav", ".webm")) else zipfile.ZIP_DEFLATED
            z.writestr(zipfile.ZipInfo(name), data, compress_type=how)


CONTAINER = """<?xml version="1.0" encoding="UTF-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
</container>"""


def _chapter(title, paragraphs, lang="en", dir_attr=""):
    body = "\n".join(f"<p>{p}</p>" for p in paragraphs)
    return f"""<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE html>
<html xmlns="http://www.w3.org/1999/xhtml" xml:lang="{lang}" lang="{lang}"{dir_attr}>
<head><title>{title}</title></head>
<body><section><h1>{title}</h1>
{body}
</section></body></html>"""


LOREM = (
    "This is a generated fixture paragraph used to exercise pagination, progress and "
    "position restoring across devices. It has enough words to wrap over several lines "
    "at typical reading sizes, so that each chapter spans more than one page."
)


def epub2_ncx_only(dest):
    chapters = [(f"ch{i}.xhtml", f"Chapter {i}") for i in range(1, 4)]
    manifest = "\n".join(
        f'<item id="c{i}" href="{href}" media-type="application/xhtml+xml"/>' for i, (href, _) in enumerate(chapters, 1)
    )
    spine = "\n".join(f'<itemref idref="c{i}"/>' for i in range(1, len(chapters) + 1))
    opf = f"""<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="uid">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:opf="http://www.idpf.org/2007/opf">
    <dc:title>An EPUB 2 Fixture</dc:title>
    <dc:creator opf:role="aut" opf:file-as="Fixture, Ada">Ada Fixture</dc:creator>
    <dc:language>en</dc:language>
    <dc:identifier id="uid">urn:uuid:7d1d9a6e-0000-4000-8000-000000000002</dc:identifier>
    <dc:date>1899</dc:date>
    <dc:description>An EPUB 2 book whose only table of contents is an NCX file.</dc:description>
    <meta name="calibre:series" content="Fixtures"/>
    <meta name="calibre:series_index" content="2"/>
  </metadata>
  <manifest>
    <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
    {manifest}
  </manifest>
  <spine toc="ncx">{spine}</spine>
</package>"""
    navpoints = "\n".join(
        f'<navPoint id="n{i}" playOrder="{i}"><navLabel><text>{t}</text></navLabel><content src="{h}"/></navPoint>'
        for i, (h, t) in enumerate(chapters, 1)
    )
    ncx = f"""<?xml version="1.0" encoding="UTF-8"?>
<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
  <head><meta name="dtb:uid" content="urn:uuid:7d1d9a6e-0000-4000-8000-000000000002"/></head>
  <docTitle><text>An EPUB 2 Fixture</text></docTitle>
  <navMap>{navpoints}</navMap>
</ncx>"""
    files = [("META-INF/container.xml", CONTAINER), ("OEBPS/content.opf", opf), ("OEBPS/toc.ncx", ncx)]
    files += [(f"OEBPS/{h}", _chapter(t, [LOREM] * 12)) for h, t in chapters]
    _write_epub(os.path.join(dest, "epub2-ncx-only.epub"), files)


def epub3(dest, filename, *, title, author, lang="en", rtl=False, paragraphs=None, cover_png=None):
    paragraphs = paragraphs or [LOREM] * 12
    chapters = [(f"ch{i}.xhtml", f"{'الفصل' if rtl else 'Chapter'} {i}") for i in range(1, 4)]
    dir_attr = ' dir="rtl"' if rtl else ""
    manifest = [
        '<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>',
        *[f'<item id="c{i}" href="{h}" media-type="application/xhtml+xml"/>' for i, (h, _) in enumerate(chapters, 1)],
    ]
    if cover_png:
        manifest.append('<item id="cover" href="cover.png" media-type="image/png" properties="cover-image"/>')
    spine_attr = ' page-progression-direction="rtl"' if rtl else ""
    modified = datetime(2026, 1, 1, tzinfo=timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    opf = f"""<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid" xml:lang="{lang}"{dir_attr}>
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title id="t1">{title}</dc:title>
    <meta refines="#t1" property="title-type">main</meta>
    <dc:title id="t2">A Generated Fixture</dc:title>
    <meta refines="#t2" property="title-type">subtitle</meta>
    <dc:creator id="a1">{author}</dc:creator>
    <dc:language>{lang}</dc:language>
    <dc:identifier id="uid">urn:uuid:7d1d9a6e-0000-4000-8000-{zlib.crc32(filename.encode()):012d}</dc:identifier>
    <meta property="dcterms:modified">{modified}</meta>
  </metadata>
  <manifest>
    {chr(10).join(manifest)}
  </manifest>
  <spine{spine_attr}>{''.join(f'<itemref idref="c{i}"/>' for i in range(1, len(chapters) + 1))}</spine>
</package>"""
    nav_items = "".join(f'<li><a href="{h}">{t}</a></li>' for h, t in chapters)
    nav = f"""<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE html>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" lang="{lang}"{dir_attr}>
<head><title>Contents</title></head>
<body><nav epub:type="toc"><ol>{nav_items}</ol></nav></body></html>"""
    files = [("META-INF/container.xml", CONTAINER), ("OEBPS/content.opf", opf), ("OEBPS/nav.xhtml", nav)]
    files += [(f"OEBPS/{h}", _chapter(t, paragraphs, lang, dir_attr)) for h, t in chapters]
    if cover_png:
        files.append(("OEBPS/cover.png", cover_png))
    _write_epub(os.path.join(dest, filename), files)


def fixed_layout(dest, filename, *, title, rtl=False, pages=9):
    """A pre-paginated EPUB 3: a picture book (or, right to left, a manga) of 600x800 pages
    with a cover alone and the rest in spreads, drawn as full-page images with a caption."""
    lang = "ja" if rtl else "en"
    side = ["right", "left"] if rtl else ["left", "right"]
    first, second = side
    items, refs, files = [], [], []
    for n in range(1, pages + 1):
        label = f"{'P' if not rtl else 'M'}{n}"
        img = page_image(label, (1200, 1600), PAGE_COLORS[(n - 1) % len(PAGE_COLORS)])
        caption = "The cover" if n == 1 else f"Page {n}: a fox goes walking in the long grass."
        xhtml = f"""<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE html>
<html xmlns="http://www.w3.org/1999/xhtml" lang="{lang}">
<head><title>{label}</title><meta name="viewport" content="width=600, height=800"/>
<style>html,body{{margin:0;padding:0;width:600px;height:800px;overflow:hidden}}
body{{position:relative}}
img{{position:absolute;left:0;top:0;width:600px;height:800px}}
p{{position:absolute;left:40px;right:40px;bottom:40px;margin:0;font:28px/1.3 serif;color:#2B1D14;
background:rgba(255,255,255,.75);padding:12px 16px}}</style></head>
<body><img src="images/p{n}.jpg" alt="{label}"/><p>{caption}</p></body></html>"""
        files += [(f"OEBPS/p{n}.xhtml", xhtml), (f"OEBPS/images/p{n}.jpg", img)]
        items.append(f'<item id="p{n}" href="p{n}.xhtml" media-type="application/xhtml+xml"/>')
        items.append(
            f'<item id="i{n}" href="images/p{n}.jpg" media-type="image/jpeg"'
            + (' properties="cover-image"' if n == 1 else "") + "/>"
        )
        # The cover stands alone; then pairs, the first page of each on the near side.
        spread = "rendition:page-spread-center" if n == 1 else f"page-spread-{first if n % 2 == 0 else second}"
        refs.append(f'<itemref idref="p{n}" properties="{spread}"/>')
    spine_attr = ' page-progression-direction="rtl"' if rtl else ""
    modified = datetime(2026, 1, 1, tzinfo=timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    opf = f"""<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid" xml:lang="{lang}"
  prefix="rendition: http://www.idpf.org/vocab/rendition/#">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>{title}</dc:title>
    <dc:creator>Ada Fixture</dc:creator>
    <dc:language>{lang}</dc:language>
    <dc:identifier id="uid">urn:uuid:7d1d9a6e-0000-4000-8000-{zlib.crc32(filename.encode()):012d}</dc:identifier>
    <meta property="dcterms:modified">{modified}</meta>
    <meta property="rendition:layout">pre-paginated</meta>
    <meta property="rendition:spread">landscape</meta>
  </metadata>
  <manifest>
    <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
    {chr(10).join(items)}
  </manifest>
  <spine{spine_attr}>{"".join(refs)}</spine>
</package>"""
    toc = [(1, "Cover"), (2, "Morning"), (6, "Evening")]
    nav_items = "".join(f'<li><a href="p{n}.xhtml">{t}</a></li>' for n, t in toc if n <= pages)
    nav = f"""<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE html>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" lang="{lang}">
<head><title>Contents</title></head>
<body><nav epub:type="toc"><ol>{nav_items}</ol></nav></body></html>"""
    files = [("META-INF/container.xml", CONTAINER), ("OEBPS/content.opf", opf), ("OEBPS/nav.xhtml", nav)] + files
    _write_epub(os.path.join(dest, filename), files)


def _figure_png(size=(1200, 800)):
    """A plotted curve on a fine grid: details worth zooming into."""
    w, h = size
    img = Image.new("RGB", size, "#FAF6EE")
    d = ImageDraw.Draw(img)
    for x in range(0, w, 40):
        d.line([(x, 0), (x, h)], fill="#5A5A8C" if x % 200 == 0 else "#C8C8D8", width=1)
    for y in range(0, h, 40):
        d.line([(0, y), (w, y)], fill="#5A5A8C" if y % 200 == 0 else "#C8C8D8", width=1)
    curve = [(x, h - 20 - int((x / w) ** 2 * (h - 40))) for x in range(0, w, 4)]
    d.line(curve, fill="#C82828", width=5)
    out = io.BytesIO()
    img.save(out, "PNG")
    return out.getvalue()


def textbook_features(dest):
    """A textbook's hard parts: figures, a wide table, code, MathML and a sidebar."""
    para = (
        "<p>Enzymes lower the activation energy of a reaction. The rate depends on temperature "
        "and pH, and each enzyme has a range where it works best.</p>"
    )
    svg = (
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 300 160" width="100%">'
        '<rect width="300" height="160" fill="#f4efe6"/>'
        '<circle cx="80" cy="80" r="50" fill="#7aa874"/><circle cx="210" cy="80" r="50" fill="#d9a441"/>'
        '<text x="80" y="85" font-size="14" text-anchor="middle">Substrate</text>'
        '<text x="210" y="85" font-size="14" text-anchor="middle">Enzyme</text>'
        '<line x1="130" y1="80" x2="160" y2="80" stroke="#333" stroke-width="3"/></svg>'
    )
    table = (
        "<table><caption>Table 2.1 Enzyme activity by temperature (°C)</caption><tr><th>Enzyme</th>"
        + "".join(f"<th>{t}°</th>" for t in range(0, 65, 5))
        + "</tr>"
        + "".join(
            f"<tr><td>{name}</td>" + "".join(f"<td>{(i * 7 + j * 3) % 97}</td>" for j in range(13)) + "</tr>"
            for i, name in enumerate(["Amylase", "Catalase", "Pepsin", "Trypsin", "Lipase"])
        )
        + "</table>"
    )
    code = (
        "<pre><code>def rate(temperature_in_celsius, optimum_temperature=37.0, width_of_curve=12.5):\n"
        "    return max(0.0, 1.0 - ((temperature_in_celsius - optimum_temperature) / width_of_curve) ** 2)"
        "</code></pre>"
    )
    mathml = (
        '<p>The Michaelis–Menten equation is <math xmlns="http://www.w3.org/1998/Math/MathML"><mi>v</mi><mo>=</mo>'
        "<mfrac><mrow><msub><mi>V</mi><mi>max</mi></msub><mo>[</mo><mi>S</mi><mo>]</mo></mrow>"
        "<mrow><msub><mi>K</mi><mi>m</mi></msub><mo>+</mo><mo>[</mo><mi>S</mi><mo>]</mo></mrow></mfrac></math>.</p>"
        '<math xmlns="http://www.w3.org/1998/Math/MathML" display="block"><mi>x</mi><mo>=</mo><mfrac><mrow><mo>−</mo>'
        "<mi>b</mi><mo>±</mo><msqrt><msup><mi>b</mi><mn>2</mn></msup><mo>−</mo><mn>4</mn><mi>a</mi><mi>c</mi></msqrt>"
        "</mrow><mrow><mn>2</mn><mi>a</mi></mrow></mfrac></math>"
    )
    chapters = [
        ("figures.xhtml", "1 Figures", "svg",
         para + '<figure><img src="images/rate.png" alt="Reaction rate against temperature"/>'
         "<figcaption>Figure 1.1 Reaction rate rises with temperature.</figcaption></figure>"
         + para + f"<figure>{svg}<figcaption>Figure 1.2 An SVG diagram.</figcaption></figure>" + para * 3),
        ("tables.xhtml", "2 Tables and code", "", para + table + para + code + para * 3),
        ("math.xhtml", "3 Math", "mathml", para + mathml + para * 3),
        ("sidebar.xhtml", "4 Sidebars", "",
         para + '<aside epub:type="sidebar" class="sidebar"><h2>Did you know?</h2>'
         "<p>Enzymes from hot-spring bacteria work best near 80 °C, which is why PCR uses them.</p></aside>" + para * 4),
    ]

    def page(title, body):
        return (
            '<?xml version="1.0" encoding="UTF-8"?>\n<html xmlns="http://www.w3.org/1999/xhtml" '
            'xmlns:epub="http://www.idpf.org/2007/ops" lang="en"><head><title>' + title + "</title>"
            '<link rel="stylesheet" href="style.css" type="text/css"/></head><body><h1>' + title + "</h1>"
            + body + "</body></html>"
        )

    items = "".join(
        f'<item id="c{i}" href="{href}" media-type="application/xhtml+xml"'
        + (f' properties="{props}"' if props else "")
        + "/>"
        for i, (href, _, props, _) in enumerate(chapters)
    )
    opf = f"""<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id">
<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
<dc:identifier id="id">urn:uuid:5d7c2f0e-9a51-4b1e-8f6a-0c0ffee70001</dc:identifier>
<dc:title>Textbook Features</dc:title><dc:creator>Ada Fixture</dc:creator><dc:language>en</dc:language>
<meta property="dcterms:modified">2026-12-09T00:00:00Z</meta></metadata>
<manifest><item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
<item id="css" href="style.css" media-type="text/css"/><item id="img" href="images/rate.png" media-type="image/png"/>
{items}</manifest>
<spine>{"".join(f'<itemref idref="c{i}"/>' for i in range(len(chapters)))}</spine></package>"""
    nav = '<nav epub:type="toc"><ol>' + "".join(f'<li><a href="{h}">{t}</a></li>' for h, t, _, _ in chapters) + "</ol></nav>"
    css = (
        "figure{margin:1em 0;text-align:center} img{max-width:100%} figcaption{font-size:.9em;font-style:italic}"
        " table{border-collapse:collapse} td,th{border:1px solid #999;padding:4px 8px}"
        " .sidebar{border:2px solid #b08d57;background:#f6efe0;padding:.5em 1em;margin:1em 0}"
    )
    files = [
        ("META-INF/container.xml", CONTAINER),
        ("OEBPS/content.opf", opf),
        ("OEBPS/nav.xhtml", page("Contents", nav).replace("<h1>Contents</h1>", "")),
        ("OEBPS/style.css", css),
        ("OEBPS/images/rate.png", _figure_png()),
    ] + [(f"OEBPS/{href}", page(title, body)) for href, title, _, body in chapters]
    _write_epub(os.path.join(dest, "textbook-features.epub"), files)


def printed_pages(dest):
    """An EPUB with a page list (B4.3): the numbers of its print edition, xi to 24.

    The parts that go wrong: a chapter wrapped in one section, a page that runs on from one
    file into the next, markers that are empty, hidden or plain anchors, and roman numerals."""
    day = itertools.count(1)

    def words(sentences):
        # No two alike, as in a real book: a place is found again by its text.
        return "".join(f"On day {next(day)} the keeper wrote down the wind, the hour and the state of the sea before the lamp was lit. "
                       for _ in range(sentences))

    marker = {
        "empty": '<span epub:type="pagebreak" role="doc-pagebreak" id="pg{0}" aria-label="{0}"></span>',
        "hidden": '<span epub:type="pagebreak" id="pg{0}" title="{0}" style="display:none">{0}</span>',
        "anchor": '<a id="pg{0}"></a>',
    }
    # The third chapter starts in the middle of page 19.
    chapters = [
        ("preface.xhtml", "Preface", "empty", ["xi", "xii"], False),
        ("one.xhtml", "1 The Lamp", "empty", list(range(1, 11)), False),
        ("two.xhtml", "2 The Log", "hidden", list(range(11, 20)), False),
        ("three.xhtml", "3 The Relief", "anchor", list(range(20, 25)), True),
    ]

    def page(title, body):
        return (
            '<?xml version="1.0" encoding="UTF-8"?>\n<html xmlns="http://www.w3.org/1999/xhtml" '
            'xmlns:epub="http://www.idpf.org/2007/ops" lang="en"><head><title>' + title + "</title></head><body>"
            + body + "</body></html>"
        )

    files, pages = [], []
    for href, title, kind, numbers, runs_on in chapters:
        body = f"<h1>{title}</h1>" + (f"<p>Still on the page before. {words(5)}</p><p>{words(5)}</p>" if runs_on else "")
        for i, n in enumerate(numbers):
            mark = marker[kind].format(n)
            pages.append((f"{href}#pg{n}", n))
            # Every other page starts in the middle of a paragraph.
            body += (f"{mark}<p>Printed page {n} starts here. " if i % 2 == 0 else f"<p>{words(3)}{mark}Printed page {n} starts here. ")
            body += f"{words(6)}</p><p>{words(8)}</p>"
        files.append((f"OEBPS/{href}", page(title, f'<section epub:type="chapter" id="{href[:-6]}">{body}</section>')))

    items = "".join(f'<item id="c{i}" href="{c[0]}" media-type="application/xhtml+xml"/>' for i, c in enumerate(chapters))
    opf = f"""<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id">
<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
<dc:identifier id="id">urn:uuid:5d7c2f0e-9a51-4b1e-8f6a-0c0ffee70002</dc:identifier>
<dc:title>Printed Pages</dc:title><dc:creator>Ada Fixture</dc:creator><dc:language>en</dc:language>
<meta property="dcterms:modified">2026-12-21T00:00:00Z</meta></metadata>
<manifest><item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>{items}</manifest>
<spine>{"".join(f'<itemref idref="c{i}"/>' for i in range(len(chapters)))}</spine></package>"""
    nav = (
        '<nav epub:type="toc"><ol>' + "".join(f'<li><a href="{c[0]}">{c[1]}</a></li>' for c in chapters) + "</ol></nav>"
        '<nav epub:type="page-list" hidden=""><ol>' + "".join(f'<li><a href="{h}">{n}</a></li>' for h, n in pages) + "</ol></nav>"
    )
    files = [("META-INF/container.xml", CONTAINER), ("OEBPS/content.opf", opf), ("OEBPS/nav.xhtml", page("Contents", nav))] + files
    _write_epub(os.path.join(dest, "printed-pages.epub"), files)


def notes_and_links(dest):
    """What a click in a book can lead to (B4.1): notes in the same file and at the back, marked as
    notes or only by a number, links to other chapters and out of the book, and pictures."""
    words = "The tide table hung by the door, and nobody had corrected it since the harbour silted up. "

    def page(title, body):
        return (
            '<?xml version="1.0" encoding="UTF-8"?>\n<html xmlns="http://www.w3.org/1999/xhtml" '
            'xmlns:epub="http://www.idpf.org/2007/ops" lang="en"><head><title>' + title + "</title></head><body><h1>"
            + title + "</h1>" + body + "</body></html>"
        )

    fill = f"<p>{words * 6}</p>"
    chapters = [
        ("one.xhtml", "1 Tides",
         f'<p id="start">The first note is at the foot of this chapter<a epub:type="noteref" href="#fn1" id="r1">1</a>. {words}</p>'
         f'<p>The second is at the back of the book<sup><a href="notes.xhtml#en1" id="r2">2</a></sup>. {words}</p>'
         f'<p>For the lamp, <a href="two.xhtml#lamp">see the next chapter</a>, or '
         f'<a href="https://example.org/tides">a page on the web</a>. {words}</p>'
         '<figure><img src="images/chart.png" alt="A chart" style="width:60%"/><figcaption>Figure 1. The chart of the harbour.</figcaption></figure>'
         + fill * 12 + '<aside epub:type="footnote" id="fn1"><p>The <em>old</em> harbour, that is. <a href="#r1" epub:type="backlink">↩</a></p></aside>'),
        ("two.xhtml", "2 Lamps", fill * 10 + f'<h2 id="lamp">The lamp</h2><p>Here is the lamp. {words * 4}</p>' + fill * 8),
        ("notes.xhtml", "Notes", f'<ol><li id="en1"><p>Rebuilt in 1874. <a href="one.xhtml#r2">↩</a></p></li>'
         f'<li id="en2"><p>Never found.</p></li></ol>' + fill * 4),
    ]
    items = "".join(f'<item id="c{i}" href="{c[0]}" media-type="application/xhtml+xml"/>' for i, c in enumerate(chapters))
    opf = f"""<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id">
<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
<dc:identifier id="id">urn:uuid:5d7c2f0e-9a51-4b1e-8f6a-0c0ffee70003</dc:identifier>
<dc:title>Notes and Links</dc:title><dc:creator>Ada Fixture</dc:creator><dc:language>en</dc:language>
<meta property="dcterms:modified">2026-12-23T00:00:00Z</meta></metadata>
<manifest><item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
<item id="img" href="images/chart.png" media-type="image/png"/>{items}</manifest>
<spine>{"".join(f'<itemref idref="c{i}"/>' for i in range(len(chapters)))}</spine></package>"""
    nav = '<nav epub:type="toc"><ol>' + "".join(f'<li><a href="{c[0]}">{c[1]}</a></li>' for c in chapters) + "</ol></nav>"
    _write_epub(os.path.join(dest, "notes-and-links.epub"), [
        ("META-INF/container.xml", CONTAINER), ("OEBPS/content.opf", opf), ("OEBPS/nav.xhtml", page("Contents", nav)),
        ("OEBPS/images/chart.png", _figure_png()),
    ] + [(f"OEBPS/{href}", page(title, body)) for href, title, body in chapters])


def _tones(count, length=1.2, rate=8000):
    """A WAV with a tone for each sentence, a little higher every time, and where each one is."""
    sound = bytearray()
    clips = []
    for i in range(count):
        step = 2 * math.pi * 220 * 2 ** (i % 13 / 12) / rate
        begin = len(sound) / rate
        sound += bytes(128 + round(40 * math.sin(step * n)) for n in range(round(length * rate)))
        clips.append((begin, len(sound) / rate))
        sound += bytes([128]) * (rate // 10)
    out = io.BytesIO()
    with wave.open(out, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(1)
        w.setframerate(rate)
        w.writeframes(bytes(sound))
    return out.getvalue(), clips


def sound_and_film(dest):
    """A book that is read out by its own recording, and has players in its pages (B15.6)."""
    head = ('<?xml version="1.0" encoding="UTF-8"?>\n<html xmlns="http://www.w3.org/1999/xhtml" '
            'xmlns:epub="http://www.idpf.org/2007/ops" lang="en"><head><title>{0}</title></head><body><h1 id="h">{0}</h1>')
    files, items, spine, toc = [], [], [], []

    def add(name, title, body, narrated=False):
        files.append((f"OEBPS/{name}.xhtml", head.format(title) + body + "</body></html>"))
        overlay = f' media-overlay="{name}-smil"' if narrated else ""
        items.append(f'<item id="{name}" href="{name}.xhtml" media-type="application/xhtml+xml"{overlay}/>')
        spine.append(f'<itemref idref="{name}"/>')
        toc.append(f'<li><a href="{name}.xhtml">{title}</a></li>')

    add("front", "Before the Recording", "<p>Nobody recorded this page.</p>")
    for number, title in enumerate(("The Bell Buoy", "The Long Swell"), 1):
        name = f"part{number}"
        ids = ["h"] + [f"s{i}" for i in range(1, 25)]
        said = [f"Sentence {i} of part {number} is about the bell out on the water, which rang whenever the swell came in "
                f"from the west and nobody was there to hear it." for i in range(1, 25)]
        body = "".join("<p>" + " ".join(f'<span id="s{i + 1}">{said[i]}</span>' for i in range(at, at + 3)) + "</p>"
                       for at in range(0, 24, 3))
        add(name, title, body, narrated=True)
        sound, clips = _tones(len(ids))
        pars = "".join(f'<par id="p{i}"><text src="../{name}.xhtml#{id}"/><audio src="../sound/{name}%20read.wav" '
                       f'clipBegin="{begin:.3f}s" clipEnd="{end:.3f}s"/></par>' for i, (id, (begin, end)) in enumerate(zip(ids, clips)))
        files += [
            (f"OEBPS/smil/{name}.smil", '<smil xmlns="http://www.w3.org/ns/SMIL" xmlns:epub="http://www.idpf.org/2007/ops" '
             f'version="3.0"><body><seq epub:textref="../{name}.xhtml" epub:type="bodymatter">{pars}</seq></body></smil>'),
            (f"OEBPS/sound/{name} read.wav", sound),
        ]
        items += [f'<item id="{name}-smil" href="smil/{name}.smil" media-type="application/smil+xml"/>',
                  f'<item id="{name}-sound" href="sound/{name}%20read.wav" media-type="audio/x-wav"/>']
    here = os.path.join(os.path.dirname(os.path.abspath(__file__)), "media")
    for kind in ("mp4", "webm"):
        with open(os.path.join(here, f"film.{kind}"), "rb") as f:
            files.append((f"OEBPS/film/film.{kind}", f.read()))
        items.append(f'<item id="{kind}" href="film/film.{kind}" media-type="video/{kind}"/>')
    add("players", "Sound and Film",
        '<p>A sound:</p><audio id="sound" controls="controls" src="sound/part1%20read.wav"></audio><p>A film:</p>'
        '<video id="film" controls="controls" width="240" height="180"><source src="film/film.mp4" type="video/mp4"/>'
        '<source src="film/film.webm" type="video/webm"/></video>'
        '<p>And one that is missing:</p><audio id="missing" controls="controls" src="sound/none.mp3"></audio>')
    add("after", "After the Film", "<p>The last page is a quiet one.</p>")
    opf = f"""<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id">
<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
<dc:identifier id="id">urn:uuid:5d7c2f0e-9a51-4b1e-8f6a-0c0ffee70004</dc:identifier>
<dc:title>Sound and Film</dc:title><dc:creator>Ada Fixture</dc:creator><dc:language>en</dc:language>
<meta property="dcterms:modified">2026-12-24T00:00:00Z</meta><meta property="media:duration">65s</meta></metadata>
<manifest><item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>{"".join(items)}</manifest>
<spine>{"".join(spine)}</spine></package>"""
    nav = head.format("Contents") + f'<nav epub:type="toc"><ol>{"".join(toc)}</ol></nav></body></html>'
    _write_epub(os.path.join(dest, "sound-and-film.epub"),
                [("META-INF/container.xml", CONTAINER), ("OEBPS/content.opf", opf), ("OEBPS/nav.xhtml", nav)] + files)


def corrupt(dest):
    good = io.BytesIO()
    with zipfile.ZipFile(good, "w") as z:
        z.writestr("mimetype", "application/epub+zip")
        z.writestr("META-INF/container.xml", CONTAINER)
        z.writestr("OEBPS/filler.bin", os.urandom(4096))
    data = good.getvalue()
    with open(os.path.join(dest, "corrupt.epub"), "wb") as f:
        f.write(data[: len(data) // 2])  # truncated: central directory missing


DRM_ENCRYPTION = """<?xml version="1.0" encoding="UTF-8"?>
<encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container"
            xmlns:enc="http://www.w3.org/2001/04/xmlenc#" xmlns:ds="http://www.w3.org/2000/09/xmldsig#">
{entries}
</encryption>"""
DRM_ENTRY = """  <enc:EncryptedData>
    <enc:EncryptionMethod Algorithm="http://www.w3.org/2001/04/xmlenc#aes128-cbc"/>
    <ds:KeyInfo><ds:KeyName>urn:uuid:00000000-0000-4000-8000-000000000000</ds:KeyName></ds:KeyInfo>
    <enc:CipherData><enc:CipherReference URI="{uri}"/></enc:CipherData>
  </enc:EncryptedData>"""
DRM_RIGHTS = """<?xml version="1.0"?>
<adept:rights xmlns:adept="http://ns.adobe.com/adept">
  <adept:licenseToken><adept:resource>urn:uuid:00000000-0000-4000-8000-000000000000</adept:resource></adept:licenseToken>
</adept:rights>"""


def broken(books, comics):
    """Files no reader can open, and one comic that should open despite a huge page."""
    d = os.path.join(books, "Broken")
    c = os.path.join(comics, "Broken")
    os.makedirs(d)
    os.makedirs(c)
    open(os.path.join(d, "empty.epub"), "wb").close()

    pdf_field_guide(d)
    whole = os.path.join(d, "field-guide.pdf")
    with open(whole, "rb") as f:
        data = f.read()
    os.remove(whole)
    with open(os.path.join(d, "cut-short.pdf"), "wb") as f:
        f.write(data[: len(data) // 2])

    with open(os.path.join(d, "wrong-extension.epub"), "wb") as f:
        f.write(page_image("Not a book", (300, 400), fmt="PNG"))

    # A readable EPUB, then the same files as a DRM-protected copy: the chapters are listed in
    # encryption.xml with a real cipher (not font obfuscation) and their bytes are scrambled.
    epub3(d, "drm-source.epub", title="A Protected Book", author="Ada Fixture")
    source = os.path.join(d, "drm-source.epub")
    with zipfile.ZipFile(source) as z:
        entries = [(i.filename, z.read(i)) for i in z.infolist() if i.filename != "mimetype"]
    os.remove(source)
    chapters = [name for name, _ in entries if name.endswith(".xhtml") and "/ch" in name]
    scrambled = [(name, bytes((b * 131 + 7) % 256 for b in data) if name in chapters else data) for name, data in entries]
    encryption = DRM_ENCRYPTION.format(entries="\n".join(DRM_ENTRY.format(uri=name) for name in chapters))
    _write_epub(os.path.join(d, "drm-protected.epub"),
                scrambled + [("META-INF/encryption.xml", encryption), ("META-INF/rights.xml", DRM_RIGHTS)])

    locked = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "desktop", "spike", "pdf", "testdata", "locked.pdf")
    shutil.copyfile(locked, os.path.join(d, "password.pdf"))

    with zipfile.ZipFile(os.path.join(c, "no-images.cbz"), "w", zipfile.ZIP_STORED) as z:
        z.writestr("ComicInfo.xml", COMICINFO.format(title="No Pages", series="Broken", number=1, manga="No", pages=0))
        z.writestr("readme.txt", "This archive has no page images.")

    with zipfile.ZipFile(os.path.join(c, "wide-page.cbz"), "w", zipfile.ZIP_STORED) as z:
        z.writestr("001.jpg", page_image("1"))
        z.writestr("002.jpg", page_image("A very wide page", (20000, 1200)))
        z.writestr("003.jpg", page_image("3"))


# ---------------------------------------------------------------------------
# Images


def page_image(label, size=(1200, 1800), color="#F5EEE1", fmt="JPEG"):
    """Returns encoded image bytes: a flat page with a big label and a frame."""
    img = Image.new("RGB", size, color)
    d = ImageDraw.Draw(img)
    w, h = size
    d.rectangle([40, 40, w - 40, h - 40], outline="#3B2A1E", width=8)
    try:
        font = ImageFont.load_default(size=min(w, h) // 6)
    except TypeError:  # Pillow < 10.1
        font = ImageFont.load_default()
    d.text((w // 2, h // 2), label, fill="#3B2A1E", font=font, anchor="mm")
    out = io.BytesIO()
    img.save(out, fmt)
    return out.getvalue()


COMICINFO = """<?xml version="1.0" encoding="utf-8"?>
<ComicInfo xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" xmlns:xsd="http://www.w3.org/2001/XMLSchema">
  <Title>{title}</Title>
  <Series>{series}</Series>
  <Number>{number}</Number>
  <Writer>Ada Fixture</Writer>
  <Year>2026</Year>
  <Summary>A generated comic used to test the CBZ pipeline.</Summary>
  <Manga>{manga}</Manga>
  <PageCount>{pages}</PageCount>
  <Pages>
    <Page Image="0" Type="FrontCover" />
  </Pages>
</ComicInfo>"""


def cbz_with_comicinfo(dest):
    path = os.path.join(dest, "Sample Series", "Sample Series 001.cbz")
    os.makedirs(os.path.dirname(path), exist_ok=True)
    fmts = ["JPEG", "PNG", "WEBP"]
    with zipfile.ZipFile(path, "w", zipfile.ZIP_STORED) as z:
        n = 8
        for i in range(n):
            fmt = fmts[i % 3]
            ext = {"JPEG": "jpg", "PNG": "png", "WEBP": "webp"}[fmt]
            label = "Cover" if i == 0 else str(i)
            size = (2400, 1800) if i == 4 else (1200, 1800)  # page 4 is a double-page spread
            z.writestr(f"{i:03d}.{ext}", page_image(label, size, PAGE_COLORS[i % len(PAGE_COLORS)], fmt))
        z.writestr("ComicInfo.xml", COMICINFO.format(title="The First One", series="Sample Series", number=1, manga="No", pages=n))


def cbz_nested_natural_sort(dest):
    path = os.path.join(dest, "Sample Series", "Sample Series 002.cbz")
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with zipfile.ZipFile(path, "w", zipfile.ZIP_STORED) as z:
        for i in [1, 2, 10, 11, 3]:  # natural order must be 1,2,3,10,11
            z.writestr(f"Sample Series 002/pages/{i}.jpg", page_image(f"p{i}", color=PAGE_COLORS[i % len(PAGE_COLORS)]))
        z.writestr("__MACOSX/Sample Series 002/pages/._1.jpg", b"\x00junk")
        z.writestr("Sample Series 002/Thumbs.db", b"junk")
        z.writestr("Sample Series 002/readme.txt", "not an image")


def cbz_manga(dest):
    path = os.path.join(dest, "manga-rtl.cbz")
    with zipfile.ZipFile(path, "w", zipfile.ZIP_STORED) as z:
        for i in range(6):
            z.writestr(f"{i + 1:02d}.png", page_image(f"R{i + 1}", color=PAGE_COLORS[i], fmt="PNG"))
        z.writestr("ComicInfo.xml", COMICINFO.format(title="Right to Left", series="Manga Fixture", number=1, manga="YesAndRightToLeft", pages=6))


# ---------------------------------------------------------------------------


def sections_one_file(dest):
    """Chapter 1 is one file holding three sections; the contents link to them by
    #id, as many textbooks do. Each section is long enough to span several
    Readium positions, so each should start at its own position."""
    sections = "\n".join(
        f'<section id="s{i}"><h2>1.{i} Section {i}</h2>\n' + "\n".join(f"<p>{LOREM}</p>" for _ in range(12)) + "</section>"
        for i in range(1, 4)
    )
    ch1 = f"""<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE html>
<html xmlns="http://www.w3.org/1999/xhtml" xml:lang="en" lang="en">
<head><title>Chapter 1</title></head>
<body><h1>1 Introduction</h1>
{sections}
</body></html>"""
    opf = """<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid" xml:lang="en">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>Sections in One File</dc:title>
    <dc:creator>Ada Fixture</dc:creator>
    <dc:language>en</dc:language>
    <dc:identifier id="uid">urn:uuid:7d1d9a6e-0000-4000-8000-000000000105</dc:identifier>
    <meta property="dcterms:modified">2026-01-01T00:00:00Z</meta>
  </metadata>
  <manifest>
    <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
    <item id="c1" href="ch1.xhtml" media-type="application/xhtml+xml"/>
    <item id="c2" href="ch2.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine><itemref idref="c1"/><itemref idref="c2"/></spine>
</package>"""
    nav = """<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE html>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" lang="en">
<head><title>Contents</title></head>
<body><nav epub:type="toc"><ol>
  <li><a href="ch1.xhtml">1 Introduction</a><ol>
    <li><a href="ch1.xhtml#s1">1.1 Section 1</a></li>
    <li><a href="ch1.xhtml#s2">1.2 Section 2</a></li>
    <li><a href="ch1.xhtml#s3">1.3 Section 3</a></li>
  </ol></li>
  <li><a href="ch2.xhtml">2 Next Chapter</a></li>
</ol></nav></body></html>"""
    files = [
        ("META-INF/container.xml", CONTAINER),
        ("OEBPS/content.opf", opf),
        ("OEBPS/nav.xhtml", nav),
        ("OEBPS/ch1.xhtml", ch1),
        ("OEBPS/ch2.xhtml", _chapter("2 Next Chapter", [LOREM] * 6)),
    ]
    _write_epub(os.path.join(dest, "sections-one-file.epub"), files)


def scripted(path):
    """A book with scripts, for web/e2e/book-policy.mjs: any that runs sets data-ran."""
    run = "try{document.documentElement.dataset.ran=1}catch(e){}"
    chapter = f"""<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" lang="en">
<head><title>Scripted</title><link rel="stylesheet" href="book.css"/><script>{run}</script><script src="book.js"></script></head>
<body><h1>Scripted</h1><nav epub:type="toc"><ol><li><a href="chapter.xhtml">Scripted</a></li></ol></nav>
<p>Readable text stays.</p><p><img src="art.png" alt="Art"/><img src="none.png" onerror="{run}" alt=""/></p></body></html>"""
    opf = """<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>Scripted Fixture</dc:title><dc:language>en</dc:language>
    <dc:identifier id="uid">urn:uuid:7d1d9a6e-0000-4000-8000-000000000199</dc:identifier>
    <meta property="dcterms:modified">2026-01-01T00:00:00Z</meta>
  </metadata>
  <manifest>
    <item id="c" href="chapter.xhtml" media-type="application/xhtml+xml" properties="nav scripted"/>
    <item id="css" href="book.css" media-type="text/css"/>
    <item id="js" href="book.js" media-type="text/javascript"/>
    <item id="art" href="art.png" media-type="image/png"/>
  </manifest>
  <spine><itemref idref="c"/></spine>
</package>"""
    _write_epub(path, [
        ("META-INF/container.xml", CONTAINER),
        ("OEBPS/content.opf", opf),
        ("OEBPS/chapter.xhtml", chapter),
        ("OEBPS/book.css", "h1 { border-top: 2px dashed }"),
        ("OEBPS/book.js", run),
        ("OEBPS/art.png", page_image("Art", (120, 90), "#B4532A", "PNG")),
    ])


# ---------------------------------------------------------------------------
# Difficult books (backlog B2.5). README.md says what to look for in each.


def _text_book(dest, filename, *, title, author, lang, chapters, css="", rtl_pages=False, uid, also=()):
    """An EPUB 3 of chapters: (href, title, lang, body). also: other languages it names."""

    def page(name, body, language=lang):
        return (
            '<?xml version="1.0" encoding="UTF-8"?>\n<!DOCTYPE html>\n<html xmlns="http://www.w3.org/1999/xhtml" '
            f'xmlns:epub="http://www.idpf.org/2007/ops" xml:lang="{language}" lang="{language}"><head><title>{name}</title>'
            f'<link rel="stylesheet" href="style.css" type="text/css"/></head><body>{body}</body></html>'
        )

    items = "".join(f'<item id="c{i}" href="{c[0]}" media-type="application/xhtml+xml"/>' for i, c in enumerate(chapters))
    direction = ' page-progression-direction="rtl"' if rtl_pages else ""
    opf = f"""<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id">
<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
<dc:identifier id="id">urn:uuid:5d7c2f0e-9a51-4b1e-8f6a-0c0ffee7{uid:04d}</dc:identifier>
<dc:title>{title}</dc:title><dc:creator>{author}</dc:creator>{"".join(f"<dc:language>{code}</dc:language>" for code in (lang, *also))}
<meta property="dcterms:modified">2026-12-24T00:00:00Z</meta></metadata>
<manifest><item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
<item id="css" href="style.css" media-type="text/css"/>{items}</manifest>
<spine{direction}>{"".join(f'<itemref idref="c{i}"/>' for i in range(len(chapters)))}</spine></package>"""
    nav = '<nav epub:type="toc"><ol>' + "".join(f'<li><a href="{c[0]}">{c[1]}</a></li>' for c in chapters) + "</ol></nav>"
    _write_epub(os.path.join(dest, filename), [
        ("META-INF/container.xml", CONTAINER), ("OEBPS/content.opf", opf), ("OEBPS/nav.xhtml", page("Contents", nav)),
        ("OEBPS/style.css", css or "p{margin:0 0 .6em}"),
    ] + [(f"OEBPS/{href}", page(name, f"<h1>{name}</h1>{body}", language)) for href, name, language, body in chapters])


def poetry(dest):
    def poem(stanzas):
        return '<div class="poem">' + "".join(
            '<div class="stanza">' + "".join(
                f'<p class="line{" in" if line.startswith("  ") else ""}">{line.strip()}</p>' for line in stanza
            ) + "</div>" for stanza in stanzas) + "</div>"

    whitman = [
        ["I celebrate myself, and sing myself,", "And what I assume you shall assume,",
         "For every atom belonging to me as good belongs to you."],
        ["I loafe and invite my soul,", "I lean and loafe at my ease observing a spear of summer grass."],
        ["My tongue, every atom of my blood, form’d from this soil, this air,",
         "Born here of parents born here from parents the same, and their parents the same,",
         "I, now thirty-seven years old in perfect health begin,", "Hoping to cease not till death."],
    ]
    blake = [
        ["Tyger Tyger, burning bright,", "  In the forests of the night;", "What immortal hand or eye,",
         "  Could frame thy fearful symmetry?"],
        ["In what distant deeps or skies,", "  Burnt the fire of thine eyes?", "On what wings dare he aspire?",
         "  What the hand, dare seize the fire?"],
    ]
    gaps = "".join(f'<p class="line gap">{line}</p>' for line in [
        "The lamp   the stair   the unlit sea", "nobody      nobody", "            and then the bell"])
    _text_book(dest, "poetry.epub", title="Lines and Stanzas", author="Ada Fixture", lang="en", uid=14, chapters=[
        ("whitman.xhtml", "Song of Myself", "en", poem(whitman * 4)),
        ("blake.xhtml", "The Tyger", "en", poem(blake * 3)),
        ("gaps.xhtml", "The Unlit Sea", "en", f'<div class="stanza">{gaps}</div>' * 6),
    ], css=".stanza{margin:0 0 1.2em;break-inside:avoid} .line{margin:0;padding-left:2em;text-indent:-2em;text-align:left}"
           " .in{padding-left:4em} .gap{white-space:pre-wrap;padding-left:0;text-indent:0}")


def footnotes_epub2(dest):
    """The older kind of note: a numbered link to a paragraph, and nothing that calls it a note."""
    words = "The keeper's log says nothing of the storm, only that the oil ran low and the glass was cleaned. "

    def page(title, body):
        return (
            '<?xml version="1.0" encoding="UTF-8"?>\n<!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.1//EN" '
            '"http://www.w3.org/TR/xhtml11/DTD/xhtml11.dtd">\n<html xmlns="http://www.w3.org/1999/xhtml" xml:lang="en">'
            f"<head><title>{title}</title></head><body><h1>{title}</h1>{body}</body></html>"
        )

    fill = f"<p>{words * 6}</p>"
    chapters = [
        ("one.xhtml", "1 The Log",
         f'<p>A note at the end of the chapter.<a id="ref1" href="#note1">[1]</a> {words}</p>'
         f'<p>A note at the end of the book.<sup><a id="ref2" href="notes.xhtml#note2">2</a></sup> {words}</p>{fill * 10}<hr/>'
         '<p id="note1"><a href="#ref1">[1]</a> The first log was lost in 1851.</p>'),
        ("two.xhtml", "2 The Glass", f'<p>Marked with a sign.<a id="ref3" href="notes.xhtml#note3">*</a> {words}</p>' + fill * 10),
        ("notes.xhtml", "Notes",
         '<p><a id="note2" href="one.xhtml#ref2">2</a>. Oil from Bergen, by the barrel.</p>'
         '<p><a id="note3" href="two.xhtml#ref3">*</a> Ground in Birmingham.</p>' + fill * 2),
    ]
    items = "".join(f'<item id="c{i}" href="{c[0]}" media-type="application/xhtml+xml"/>' for i, c in enumerate(chapters))
    uid = "urn:uuid:5d7c2f0e-9a51-4b1e-8f6a-0c0ffee70015"
    opf = f"""<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="id">
<metadata xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:opf="http://www.idpf.org/2007/opf">
<dc:identifier id="id">{uid}</dc:identifier><dc:title>Notes the Old Way</dc:title>
<dc:creator opf:role="aut">Ada Fixture</dc:creator><dc:language>en</dc:language></metadata>
<manifest><item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>{items}</manifest>
<spine toc="ncx">{"".join(f'<itemref idref="c{i}"/>' for i in range(len(chapters)))}</spine></package>"""
    points = "".join(
        f'<navPoint id="n{i}" playOrder="{i}"><navLabel><text>{c[1]}</text></navLabel><content src="{c[0]}"/></navPoint>'
        for i, c in enumerate(chapters, 1))
    ncx = f"""<?xml version="1.0" encoding="UTF-8"?>
<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1"><head><meta name="dtb:uid" content="{uid}"/></head>
<docTitle><text>Notes the Old Way</text></docTitle><navMap>{points}</navMap></ncx>"""
    _write_epub(os.path.join(dest, "footnotes-epub2.epub"), [
        ("META-INF/container.xml", CONTAINER), ("OEBPS/content.opf", opf), ("OEBPS/toc.ncx", ncx),
    ] + [(f"OEBPS/{href}", page(title, body)) for href, title, body in chapters])


def vertical_japanese(dest):
    opening = (
        '<p><ruby>吾輩<rt>わがはい</rt></ruby>は猫である。名前はまだ無い。</p>'
        '<p>どこで生れたかとんと見当がつかぬ。何でも薄暗いじめじめした所でニャーニャー泣いていた事だけは記憶している。'
        '吾輩はここで始めて人間というものを見た。</p>'
    )
    marks = (
        '<p>「本当に？」と彼は言った――そして<em class="dots">黙った</em>……。</p>'
        '<p>明治<span class="tcy">38</span>年<span class="tcy">1</span>月、『ホトトギス』に発表。English words lie on their side.</p>'
    )
    chapters = [(f"ch{n}.xhtml", name, "ja", opening * 6 + marks + opening * 4) for n, name in [(1, "第一章"), (2, "第二章")]]
    _text_book(dest, "vertical-japanese.epub", title="縦書きの見本", author="見本 花子", lang="ja", uid=16, rtl_pages=True, chapters=chapters,
               css="html{writing-mode:vertical-rl;-webkit-writing-mode:vertical-rl;-epub-writing-mode:vertical-rl}"
                   " p{margin:0;text-indent:1em} .dots{font-style:normal;text-emphasis:filled sesame;-webkit-text-emphasis:filled sesame}"
                   " .tcy{text-combine-upright:all;-webkit-text-combine:horizontal}")


def greek_and_cyrillic(dest):
    def lines(*text):
        return "<p>" + "<br/>".join(text) + "</p>"

    homer = lines("Ἄνδρα μοι ἔννεπε, Μοῦσα, πολύτροπον, ὃς μάλα πολλὰ", "πλάγχθη, ἐπεὶ Τροίης ἱερὸν πτολίεθρον ἔπερσεν·")
    cavafy = lines("Σα βγεις στον πηγαιμό για την Ιθάκη,", "να εύχεσαι νάναι μακρύς ο δρόμος,", "γεμάτος περιπέτειες, γεμάτος γνώσεις.")
    tolstoy = ("<p>Все счастливые семьи похожи друг на друга, каждая несчастливая семья несчастлива по-своему.</p>"
               "<p>Всё смешалось в доме Облонских. <em>Съешь же ещё этих мягких французских булок, да выпей чаю.</em></p>")
    local = "бгдпт"
    _text_book(dest, "greek-and-cyrillic.epub", title="Ἑλληνικά и кириллица", author="Ада Фикстура", lang="el", also=("ru",), uid=17, chapters=[
        ("homer.xhtml", "Ὀδύσσεια", "grc", homer * 12),
        ("cavafy.xhtml", "Ιθάκη", "el", cavafy * 10),
        ("tolstoy.xhtml", "Анна Каренина", "ru", tolstoy * 8),
        ("local.xhtml", "Српски и български", "ru",
         "".join(f'<p lang="{lang}" xml:lang="{lang}">{name}: {local} <em>{local}</em> <b>{local}</b></p>'
                 for lang, name in [("ru", "русский"), ("sr", "српски"), ("bg", "български")])),
    ])


def undeclared_rtl(dest):
    """Hebrew without page-progression-direction, as many real books are: the language decides."""
    text = '<p dir="rtl">בראשית ברא אלהים את השמים ואת הארץ. והארץ היתה תהו ובהו וחשך על פני תהום.</p>'
    _text_book(dest, "undeclared-rtl.epub", title="ספר לדוגמה", author="עדה דוגמה", lang="he", uid=18, chapters=[
        (f"ch{n}.xhtml", f"פרק {n}", "he", text * 14) for n in (1, 2)], css="body{direction:rtl}")


def _art(size, draw):
    img = Image.new("RGB", size, "#F5EEE1")
    draw(ImageDraw.Draw(img))
    out = io.BytesIO()
    img.save(out, "JPEG")
    return out.getvalue()


def cbz_webtoon(dest):
    """One strip, 800 pixels wide, cut every 4,000 pixels without regard for the panels."""
    width, cut, cuts = 800, 4000, 5
    strip = Image.new("RGB", (width, cut * cuts), "#F5EEE1")
    d = ImageDraw.Draw(strip)
    for i, top in enumerate(range(300, cut * cuts - 1000, 1300)):  # some panels cross a cut
        d.rectangle([60, top, width - 60, top + 1000], fill=PAGE_COLORS[(i + 1) % len(PAGE_COLORS)], outline="#3B2A1E", width=8)
        d.text((width // 2, top + 500), f"Panel {i + 1}", fill="#FFFFFF", font=ImageFont.load_default(size=90), anchor="mm")
    with zipfile.ZipFile(os.path.join(dest, "webtoon.cbz"), "w", zipfile.ZIP_STORED) as z:
        for i in range(cuts):
            out = io.BytesIO()
            strip.crop((0, i * cut, width, (i + 1) * cut)).save(out, "JPEG")
            z.writestr(f"{i + 1:03d}.jpg", out.getvalue())
        z.writestr("ComicInfo.xml", COMICINFO.format(title="The Long Way Down", series="Webtoon Fixture", number=1, manga="No", pages=cuts))


def cbz_manga_spreads(dest):
    """Right to left: a cover, a pair, a double page in one picture, and a double page in two."""

    def half(right):
        def draw(d):
            d.rectangle([0 if right else 40, 40, 1160 if right else 1200, 1760], outline="#3B2A1E", width=8)
            # One circle across the gutter: it closes only with the right-hand page on the right.
            d.ellipse([-500, 400, 500, 1400] if right else [700, 400, 1700, 1400], outline="#8C2F2A", width=30)
            d.text((800 if right else 400, 200), "5 (right)" if right else "6 (left)", fill="#3B2A1E",
                   font=ImageFont.load_default(size=120), anchor="mm")
        return draw

    with zipfile.ZipFile(os.path.join(dest, "manga-spreads.cbz"), "w", zipfile.ZIP_STORED) as z:
        pages = [page_image("Cover", color=PAGE_COLORS[2]), page_image("2 (right)"), page_image("3 (left)"),
                 page_image("4, both pages", (2400, 1800), PAGE_COLORS[1]),
                 _art((1200, 1800), half(True)), _art((1200, 1800), half(False)),
                 page_image("7 (right)"), page_image("8 (left)")]
        for i, data in enumerate(pages, 1):
            z.writestr(f"{i:03d}.jpg", data)
        z.writestr("ComicInfo.xml", COMICINFO.format(title="Across the Gutter", series="Manga Spreads", number=1,
                                                     manga="YesAndRightToLeft", pages=len(pages)))


def _write_7z(path, files):
    """A 7-Zip archive that stores its files, written by hand so that no 7z program is needed."""

    def number(n):  # 7-Zip's own variable-length number
        first, mask, rest = 0, 0x80, b""
        for size in range(8):
            if n < 1 << (7 * (size + 1)):
                return bytes([first | (n >> (8 * size))]) + rest
            rest += bytes([(n >> (8 * size)) & 0xFF])
            first |= mask
            mask >>= 1
        return b"\xff" + n.to_bytes(8, "little")

    data = b"".join(content for _, content in files)
    names = b"\x00" + b"".join(name.encode("utf-16-le") + b"\x00\x00" for name, _ in files)
    header = (
        b"\x01\x04"  # header, streams
        + b"\x06" + number(0) + number(1) + b"\x09" + number(len(data)) + b"\x00"  # one packed stream
        + b"\x07\x0b" + number(1) + b"\x00" + number(1) + b"\x01\x00"  # one folder, one coder: copy
        + b"\x0c" + number(len(data)) + b"\x00"
        + b"\x08\x0d" + number(len(files)) + b"\x09" + b"".join(number(len(c)) for _, c in files[:-1])
        + b"\x0a\x01" + b"".join(zlib.crc32(c).to_bytes(4, "little") for _, c in files) + b"\x00"
        + b"\x00"
        + b"\x05" + number(len(files)) + b"\x11" + number(len(names)) + names + b"\x00"
        + b"\x00"
    )
    start = len(data).to_bytes(8, "little") + len(header).to_bytes(8, "little") + zlib.crc32(header).to_bytes(4, "little")
    with open(path, "wb") as f:
        f.write(b"7z\xbc\xaf\x27\x1c\x00\x04" + zlib.crc32(start).to_bytes(4, "little") + start + data + header)


def cb7_stored(dest):
    pages = [(f"{i}.jpg", page_image("Cover" if i == 1 else str(i), color=PAGE_COLORS[i % len(PAGE_COLORS)])) for i in (1, 2, 10, 11)]
    info = COMICINFO.format(title="Packed by 7-Zip", series="Formats Fixture", number=1, manga="No", pages=len(pages))
    _write_7z(os.path.join(dest, "stored.cb7"), [*pages, ("ComicInfo.xml", info.encode())])


# ---------------------------------------------------------------------------
# PDF (written by hand: no library needed)


def _pdf_text(s):
    return "(" + s.replace("\\", "\\\\").replace("(", "\\(").replace(")", "\\)") + ")"


def _write_pdf(path, pages, *, info=None, outline=None, labels=None):
    """pages: list of (width, height, content stream str). outline: nested
    [(title, page_index, children)]. labels: a /PageLabels number tree's body. Writes one Helvetica font for every page."""
    objects = []  # index i holds object i+1

    def add(body):
        objects.append(body)
        return len(objects)

    def reserve():
        objects.append(None)
        return len(objects)

    catalog, pages_id = reserve(), reserve()
    font = add("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")
    page_ids = []
    for width, height, content in pages:
        data = content.encode("latin-1")
        stream = add(f"<< /Length {len(data)} >>\nstream\n" + content + "\nendstream")
        page_ids.append(add(f"<< /Type /Page /Parent {pages_id} 0 R /MediaBox [0 0 {width} {height}] "
                            f"/Resources << /Font << /F1 {font} 0 R >> >> /Contents {stream} 0 R >>"))
    objects[pages_id - 1] = f"<< /Type /Pages /Kids [{' '.join(f'{p} 0 R' for p in page_ids)}] /Count {len(page_ids)} >>"

    extra = ""
    if labels:
        extra += f" /PageLabels << /Nums [{labels}] >>"
    if outline:
        root = reserve()

        def items(entries, parent):
            ids = [reserve() for _ in entries]
            total = 0
            for i, (title, page, children) in enumerate(entries):
                fields = [f"/Title {_pdf_text(title)}", f"/Parent {parent} 0 R", f"/Dest [{page_ids[page]} 0 R /Fit]"]
                if i > 0:
                    fields.append(f"/Prev {ids[i - 1]} 0 R")
                if i + 1 < len(ids):
                    fields.append(f"/Next {ids[i + 1]} 0 R")
                if children:
                    first, last, count = items(children, ids[i])
                    fields += [f"/First {first} 0 R", f"/Last {last} 0 R", f"/Count {count}"]
                    total += count
                objects[ids[i] - 1] = "<< " + " ".join(fields) + " >>"
                total += 1
            return ids[0], ids[-1], total

        first, last, count = items(outline, root)
        objects[root - 1] = f"<< /Type /Outlines /First {first} 0 R /Last {last} 0 R /Count {count} >>"
        extra += f" /Outlines {root} 0 R /PageMode /UseOutlines"
    objects[catalog - 1] = f"<< /Type /Catalog /Pages {pages_id} 0 R{extra} >>"
    trailer_info = ""
    if info:
        info_id = add("<< " + " ".join(f"/{k} {_pdf_text(v)}" for k, v in info.items()) + " >>")
        trailer_info = f" /Info {info_id} 0 R"

    out = bytearray(b"%PDF-1.4\n%\xe2\xe3\xcf\xd3\n")
    offsets = []
    for i, body in enumerate(objects, 1):
        offsets.append(len(out))
        out += f"{i} 0 obj\n{body}\nendobj\n".encode("latin-1")
    xref = len(out)
    out += f"xref\n0 {len(objects) + 1}\n0000000000 65535 f \n".encode()
    for off in offsets:
        out += f"{off:010d} 00000 n \n".encode()
    out += f"trailer\n<< /Size {len(objects) + 1} /Root {catalog} 0 R{trailer_info} >>\nstartxref\n{xref}\n%%EOF\n".encode()
    with open(path, "wb") as f:
        f.write(out)


def _pdf_text_page(heading, number, width=432, height=648, lines=30):
    words = ("field notes on hedgerows moss lichen and the slow work of rain on old stone walls "
             "where wrens nest and the light comes late in winter").split()
    body = [" ".join(words[(i * 7 + j) % len(words)] for j in range(9)).capitalize() + "." for i in range(lines)]
    text = " Tj T* ".join(_pdf_text(line) for line in body)
    content = f"BT /F1 11 Tf 14 TL 54 {height - 110} Td {text} Tj ET"
    if heading:
        content = f"BT /F1 22 Tf 54 {height - 72} Td {_pdf_text(heading)} Tj ET\n" + content
    return width, height, content + f"\nBT /F1 9 Tf {width / 2 - 4} 30 Td ({number}) Tj ET"


def pdf_page_labels(dest):
    """A PDF whose front matter is numbered in roman numerals: i to iv, then 1 to 8."""
    _write_pdf(
        os.path.join(dest, "page-labels.pdf"),
        [_pdf_text_page({0: "Preface", 4: "Chapter 1"}.get(i), n) for i, n in enumerate(["i", "ii", "iii", "iv", *range(1, 9)])],
        info={"Title": "Page Labels", "Author": "Ada Fixture"},
        outline=[("Preface", 0, []), ("Chapter 1", 4, [("Section 1.1", 6, [])])],
        labels="0 << /S /r >> 4 << /S /D >>",
    )


def pdf_field_guide(dest):
    cover = (432, 648, "0.70 0.33 0.16 rg 0 0 432 648 re f\n0.96 0.93 0.88 rg 36 300 360 4 re f\n"
                       "BT /F1 34 Tf 0.96 0.93 0.88 rg 36 400 Td (A Small Field Guide) Tj ET\n"
                       "BT /F1 16 Tf 0.96 0.93 0.88 rg 36 260 Td (Ada Fixture) Tj ET")
    headings = {1: "Part One", 2: "Chapter 1: Hedgerows", 4: "Chapter 2: Moss", 7: "Part Two",
                8: "Chapter 3: Stone Walls", 11: "Notes"}
    pages = [cover] + [_pdf_text_page(headings.get(i), i + 1) for i in range(1, 12)]
    _write_pdf(
        os.path.join(dest, "field-guide.pdf"),
        pages,
        info={"Title": "A Small Field Guide", "Author": "Ada Fixture", "Subject": "A twelve-page PDF for the scanner and readers.",
              "CreationDate": "D:20190314120000Z", "Producer": "make_fixtures.py"},
        outline=[
            ("Cover", 0, []),
            ("Part One", 1, [("Chapter 1: Hedgerows", 2, []), ("Chapter 2: Moss", 4, [])]),
            ("Part Two", 7, [("Chapter 3: Stone Walls", 8, [])]),
            ("Notes", 11, []),
        ],
    )


def pdf_untitled(dest):
    pages = [_pdf_text_page("Draft", 1), _pdf_text_page("A wide table", 2, width=792, height=612, lines=20),
             _pdf_text_page(None, 3)]
    _write_pdf(os.path.join(dest, "untitled.pdf"), pages, info={"Title": "Microsoft Word - draft3.docx"})


def pdf_two_column(dest):
    """A paper: a title across the page, two columns, and a table across both on page 2."""
    words = ("the tide enters the estuary twice a day and leaves behind it silt shells and the small "
             "bones of birds which the survey counted by hand over eleven winters").split()

    def column(x, top, lines, start, first):
        body = " Tj T* ".join(
            _pdf_text(first if i == 0 else " ".join(words[(start + i * 5 + j) % len(words)] for j in range(7))) for i in range(lines))
        return f"BT /F1 9.5 Tf 12 TL {x} {top} Td {body} Tj ET\n"

    pages = []
    for n in range(1, 5):
        content = f"BT /F1 8 Tf 54 760 Td (Estuary Survey, {n}) Tj ET\n"
        top = 730
        if n == 1:
            content += "BT /F1 20 Tf 110 710 Td (Eleven Winters on the Estuary) Tj ET\nBT /F1 11 Tf 270 688 Td (Ada Fixture) Tj ET\n"
            top = 650
        if n == 2:
            content += "".join(f"BT /F1 9 Tf {54 + 72 * c} {720 - 14 * r} Td ({'Winter' if r == 0 and c == 0 else (r + 1914 if c == 0 else r * c * 7)}) Tj ET\n"
                               for r in range(6) for c in range(7)) + "0.5 w 54 640 m 558 640 l S\n"
            top = 610
        lines = (top - 80) // 12
        content += column(54, top, lines, n * 3, f"Page {n} left column starts here.")
        content += column(318, top, lines, n * 11, f"Page {n} right column starts here.")
        pages.append((612, 792, content))
    _write_pdf(os.path.join(dest, "two-column.pdf"), pages, info={"Title": "Eleven Winters on the Estuary", "Author": "Ada Fixture"})


def pdf_scanned(dest):
    """Pages that are only pictures: grey paper, turned a degree or so, with no text to select."""
    pages = []
    for n, angle in enumerate([0.8, -1.2, 0.4], 1):
        img = Image.new("L", (1275, 1650), 232)
        d = ImageDraw.Draw(img)
        d.text((150, 140), f"Chapter {n}", fill=40, font=ImageFont.load_default(size=56))
        for i in range(32):
            d.text((150, 260 + i * 40), "The harbour master kept the scanned ledger in a tin box, line " + str(i + 1),
                   fill=50, font=ImageFont.load_default(size=28))
        pages.append(img.rotate(angle, resample=Image.Resampling.BICUBIC, fillcolor=205))
    made = datetime(2026, 1, 1, tzinfo=timezone.utc).timetuple()
    pages[0].save(os.path.join(dest, "scanned.pdf"), "PDF", save_all=True, append_images=pages[1:], resolution=150,
                  title="The Harbour Ledger", author="Ada Fixture", creationDate=made, modDate=made)


def main():
    if len(sys.argv) == 3 and sys.argv[1] == "--scripted":
        return scripted(sys.argv[2])
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    root = sys.argv[1]
    books = os.path.join(root, "Books", "Fixtures")
    comics = os.path.join(root, "Comics")
    # Generated folders are rebuilt from scratch; downloaded books are left alone.
    for d in (books, comics):
        shutil.rmtree(d, ignore_errors=True)
        os.makedirs(d)

    epub2_ncx_only(books)
    epub3(
        books,
        "rtl-arabic.epub",
        title="كتاب تجريبي",
        author="مؤلف تجريبي",
        lang="ar",
        rtl=True,
        paragraphs=["هذا نص تجريبي لاختبار اتجاه الصفحات من اليمين إلى اليسار وحفظ موضع القراءة بين الأجهزة."] * 20,
    )
    epub3(books, "no-cover.epub", title="A Book Without a Cover", author="Ada Fixture")
    epub3(
        books,
        "with-cover.epub",
        title="A Book With a Cover",
        author="Ada Fixture",
        cover_png=page_image("Cover", (600, 900), "#B4532A", "PNG"),
    )
    corrupt(books)
    sections_one_file(books)
    fixed_layout(books, "picture-book.epub", title="A Fox in the Grass")
    fixed_layout(books, "manga-fixed-layout.epub", title="Manga Fixture: Fixed Layout", rtl=True)
    pdf_field_guide(books)
    pdf_untitled(books)
    textbook_features(books)
    printed_pages(books)
    notes_and_links(books)
    sound_and_film(books)
    pdf_page_labels(books)
    poetry(books)
    footnotes_epub2(books)
    vertical_japanese(books)
    greek_and_cyrillic(books)
    undeclared_rtl(books)
    pdf_two_column(books)
    pdf_scanned(books)

    cbz_with_comicinfo(comics)
    cbz_nested_natural_sort(comics)
    cbz_manga(comics)
    cbz_webtoon(comics)
    cbz_manga_spreads(comics)
    cb7_stored(comics)
    broken(books, comics)
    print(f"fixtures written to {books} and {comics}")


if __name__ == "__main__":
    main()
