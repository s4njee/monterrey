"""Regenerate the checked-in desktop reader fixtures using Pillow and the RAR CLI."""

import io
import os
import shutil
import subprocess
import sys
from pathlib import Path
from tempfile import TemporaryDirectory
from zipfile import ZIP_DEFLATED, ZipFile, ZipInfo

from PIL import Image, ImageDraw

DEST = Path(__file__).resolve().parent
DESKTOP = DEST.parents[2]
sys.dont_write_bytecode = True
sys.path[:0] = [
    str(DESKTOP.parent / "tools/sample-library"),
    str(DESKTOP / "spike/pdf"),
]
from fixtures import main as make_pdf_fixtures
from make_fixtures import (
    COMICINFO,
    CONTAINER,
    _write_epub,
    epub2_ncx_only,
    epub3,
    fixed_layout,
)


def scripted_epub(dest):
    package = """<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="book-id">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:identifier id="book-id">urn:uuid:57fa8a56-f03a-4aa4-b1ef-dcf3c4eb7d77</dc:identifier>
    <dc:title>Scripted Fixture</dc:title><dc:language>en</dc:language>
    <meta property="dcterms:modified">2026-01-01T00:00:00Z</meta>
  </metadata>
  <manifest>
    <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
    <item id="chapter" href="chapter.xhtml" media-type="application/xhtml+xml" properties="scripted remote-resources"/>
    <item id="script" href="label.js" media-type="text/javascript"/>
    <item id="image" href="https://reader-fixture.invalid/pixel.png" media-type="image/png"/>
    <item id="local-image" href="local.png" media-type="image/png"/>
    <item id="local-style" href="chapter.css" media-type="text/css"/>
  </manifest>
  <spine><itemref idref="chapter"/></spine>
</package>"""
    nav = """<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
<head><title>Contents</title></head><body><nav epub:type="toc">
<ol><li><a href="chapter.xhtml">Fixture chapter</a></li></ol></nav></body></html>"""
    chapter = """<html xmlns="http://www.w3.org/1999/xhtml">
<head><title>Fixture chapter</title><link rel="stylesheet" href="chapter.css"/></head><body>
<p id="label">Fixture text</p>
<img id="local" src="local.png" alt="Local fixture image"/>
<img id="remote" src="https://reader-fixture.invalid/pixel.png" alt="Remote fixture image"/>
<a id="external-link" href="https://reader-fixture.invalid/">External fixture link</a>
<a id="internal-link" href="#label">Jump to the label</a>
<script src="label.js"></script></body></html>"""
    _write_epub(
        dest / "scripted.epub",
        [
            ("META-INF/container.xml", CONTAINER),
            ("OEBPS/content.opf", package),
            ("OEBPS/nav.xhtml", nav),
            ("OEBPS/chapter.xhtml", chapter),
            ("OEBPS/local.png", page(1, (48, 64))),
            ("OEBPS/chapter.css", "#label { border-left: 3px solid rgb(34, 68, 102); }\n"),
            (
                "OEBPS/label.js",
                "document.getElementById('label').textContent = 'Fixture script ran';\n",
            ),
        ],
    )


def typography_epub(dest):
    package = """<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="book-id">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:identifier id="book-id">urn:monterrey:fixture:typography</dc:identifier>
    <dc:title>Typography Fixture</dc:title><dc:language>en</dc:language>
    <meta property="dcterms:modified">2026-01-01T00:00:00Z</meta>
  </metadata>
  <manifest>
    <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
    <item id="one" href="mixed.xhtml" media-type="application/xhtml+xml"/>
    <item id="two" href="vertical.xhtml" media-type="application/xhtml+xml"/>
    <item id="style" href="publisher.css" media-type="text/css"/>
  </manifest>
  <spine><itemref idref="one"/><itemref idref="two"/></spine>
</package>"""
    head = '<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"'
    nav = head + """><head><title>Contents</title></head><body><nav epub:type="toc"><ol>
<li><a href="mixed.xhtml">Mixed typography</a></li><li><a href="vertical.xhtml">Vertical Japanese</a></li>
</ol></nav></body></html>"""
    paragraphs = "".join(f'<p id="passage-{i}">Passage {i}. A reader can return to these distinctive words. '
                         "Café, naïve and crème brûlée test accented Latin. The long line wraps around the margin.</p>"
                         for i in range(1, 31))
    mixed = head + """ lang="en" xml:lang="en"><head><title>Mixed typography</title>
<link rel="stylesheet" href="publisher.css"/></head><body><h1>Mixed typography</h1>
<p id="sample">Café and crème brûlée. <em>Emphasis</em>. <span lang="ar" dir="rtl">مرحبًا بالعالم</span>.
<span lang="ja">日本語の本 <ruby>東京<rt>とうきょう</rt></ruby></span> 😀
<a href="#note" epub:type="noteref">See note</a>.</p>
<aside id="note" epub:type="footnote"><p>A footnote retains its meaning.</p></aside>
<table><caption>A fixture table</caption><tbody><tr><th>Head</th><td>A long table cell</td></tr></tbody></table>
<pre id="code">first line of code
    preserved indentation
    long~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~long</pre>
<p id="poem">A poetic line<br/>And another line</p>""" + paragraphs + "</body></html>"
    vertical = head + """ lang="ja" xml:lang="ja" class="vertical"><head><title>Vertical Japanese</title>
<link rel="stylesheet" href="publisher.css"/></head><body><h1>縦書きの本</h1>
<p>日本語の<ruby>東京<rt>とうきょう</rt></ruby>と縦書きを読めます。小さなサンプルです。</p>
</body></html>"""
    _write_epub(dest / "typography.epub", [
        ("META-INF/container.xml", CONTAINER), ("OEBPS/content.opf", package), ("OEBPS/nav.xhtml", nav),
        ("OEBPS/mixed.xhtml", mixed), ("OEBPS/vertical.xhtml", vertical),
        ("OEBPS/publisher.css", "#sample{font-family:serif;line-height:1.34} .vertical{writing-mode:vertical-rl}"),
    ])


def epub3_fidelity(dest):
    package = """<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="book-id">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:identifier id="book-id">urn:monterrey:fixture:epub3-fidelity</dc:identifier>
    <dc:title>EPUB 3 Fidelity</dc:title><dc:language>en</dc:language>
    <meta property="dcterms:modified">2026-01-01T00:00:00Z</meta>
  </metadata>
  <manifest>
    <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
    <item id="composition" href="composition.xhtml" media-type="application/xhtml+xml" properties="mathml svg"/>
    <item id="vertical" href="vertical.xhtml" media-type="application/xhtml+xml"/>
    <item id="notes" href="notes.xhtml" media-type="application/xhtml+xml"/>
    <item id="plate" href="plate.svg" media-type="image/svg+xml"/>
    <item id="style" href="fidelity.css" media-type="text/css"/>
    <item id="flow-style" href="flow.css" media-type="text/css"/>
  </manifest>
  <spine><itemref idref="composition"/><itemref idref="vertical"/><itemref idref="notes"/></spine>
</package>"""
    html = '<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"'
    nav = html + """><head><title>Contents</title></head><body><nav epub:type="toc"><ol>
<li><a href="composition.xhtml">Mixed composition</a></li><li><a href="vertical.xhtml">Vertical Japanese</a></li>
<li><a href="notes.xhtml">Footnotes</a></li></ol></nav></body></html>"""
    composition = html + """ lang="en" xml:lang="en"><head><title>Mixed composition</title>
<link rel="stylesheet" href="fidelity.css"/></head><body>
<h1 id="composition">Mixed composition</h1>
<p>Inline <em>emphasis</em> and a displayed fraction.</p>
<p id="formula"><math xmlns="http://www.w3.org/1998/Math/MathML" display="block" alttext="one plus x over two">
<mfrac id="fraction"><mrow id="numerator"><mn>1</mn><mo>+</mo><mi>x</mi></mrow><mn id="denominator">2</mn></mfrac>
</math></p>
<figure id="graphics">
  <svg xmlns="http://www.w3.org/2000/svg" width="144" height="84" viewBox="0 0 144 84" role="img" aria-label="Copper circle">
    <defs><circle id="circle" r="27" fill="#bc4f26"/></defs>
    <rect id="inline-box" width="144" height="84" fill="#f4dfc4"/>
    <use href="#circle" x="72" y="42"/>
  </svg>
  <img id="external-svg" src="plate.svg" alt="Blue diamond" width="144" height="84"/>
  <figcaption>Inline symbol and linked SVG illustration</figcaption>
</figure>
<p id="arabic" dir="rtl" lang="ar" xml:lang="ar"><span id="first-arabic">مرحبًا بالعالم</span>
<bdi id="arabic-number" dir="ltr">2026</bdi> نص عربي مختلط.</p>
<p id="note-reference"><a href="notes.xhtml#local-note" epub:type="noteref">Read the fixture footnote</a>.</p>
</body></html>"""
    vertical = html + """ lang="ja" xml:lang="ja" class="vertical"><head><title>Vertical Japanese</title>
<link rel="stylesheet" href="fidelity.css"/></head><body><h1 id="vertical">縦書きの本</h1>
<p id="vertical-prose">日本語の<ruby id="vertical-ruby">東京<rt>とうきょう</rt></ruby>を縦書きで読みます。</p>
<p>次の段落では右の行から左の行へ進みます。</p></body></html>"""
    notes = html + """ lang="en"><head><title>Footnotes</title></head><body>
<h1>Footnotes</h1><aside id="local-note" epub:type="footnote"><p id="footnote-text">The footnote belongs to this book.</p>
<p><a href="composition.xhtml#note-reference">Back to the reference</a></p></aside></body></html>"""
    plate = """<svg xmlns="http://www.w3.org/2000/svg" width="144" height="84" viewBox="0 0 144 84">
  <rect width="144" height="84" fill="#cce3e8"/>
  <path d="m72 12 40 30-40 30-40-30z" fill="#226481"/>
</svg>"""
    css = """@import "flow.css";
#graphics { margin-inline: 0 }
#graphics svg, #graphics img { vertical-align: middle }
#graphics figcaption { padding-inline-start: 28px; background: url('plate.svg') left center / 24px auto no-repeat }
"""
    flow = ".vertical { writing-mode: vertical-rl; font-family: 'Noto Sans CJK JP', sans-serif }"
    _write_epub(dest / "epub3-fidelity.epub", [
        ("META-INF/container.xml", CONTAINER), ("OEBPS/content.opf", package), ("OEBPS/nav.xhtml", nav),
        ("OEBPS/composition.xhtml", composition), ("OEBPS/vertical.xhtml", vertical), ("OEBPS/notes.xhtml", notes),
        ("OEBPS/plate.svg", plate), ("OEBPS/fidelity.css", css), ("OEBPS/flow.css", flow),
    ])


def page(number, size):
    image = Image.new("RGB", size, "#f5eee1")
    ImageDraw.Draw(image).text((5, 5), str(number), fill="#2b1d14")
    with io.BytesIO() as out:
        image.save(out, format="PNG")
        return out.getvalue()


def fixed_layout_epub2(dest):
    opf = """<package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="uid">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>Legacy Fixed Layout</dc:title><dc:language>en</dc:language>
    <dc:identifier id="uid">urn:uuid:57fa8a56-f03a-4aa4-b1ef-dcf3c4eb7d78</dc:identifier>
  </metadata>
  <manifest>
    <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
    <item id="p1" href="p1.xhtml" media-type="application/xhtml+xml"/>
    <item id="p2" href="p2.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine toc="ncx"><itemref idref="p1"/><itemref idref="p2"/></spine>
</package>"""
    ncx = """<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
  <head><meta name="dtb:uid" content="urn:uuid:57fa8a56-f03a-4aa4-b1ef-dcf3c4eb7d78"/></head>
  <docTitle><text>Legacy Fixed Layout</text></docTitle>
  <navMap><navPoint id="p1" playOrder="1"><navLabel><text>Cover</text></navLabel>
    <content src="p1.xhtml"/></navPoint></navMap>
</ncx>"""
    xhtml = """<html xmlns="http://www.w3.org/1999/xhtml"><head><title>Page {0}</title>
<meta name="viewport" content="width=600, height=800"/></head>
<body><p>Page {0}</p></body></html>"""
    _write_epub(
        dest / "fixed-layout-epub2.epub",
        [
            ("META-INF/container.xml", CONTAINER),
            ("META-INF/com.apple.ibooks.display-options.xml",
             '<display_options><platform name="*"><option name="fixed-layout">true</option></platform></display_options>'),
            ("OEBPS/content.opf", opf),
            ("OEBPS/toc.ncx", ncx),
            ("OEBPS/p1.xhtml", xhtml.format(1)),
            ("OEBPS/p2.xhtml", xhtml.format(2)),
        ],
    )


def comics(dest, scratch):
    entries = {
        "Issue/pages/10.png": page(10, (96, 64)),
        "Issue/pages/2.png": page(2, (48, 64)),
        "Issue/notes.txt": b"This is not a comic page.\n",
        "ComicInfo.xml": COMICINFO.format(
            title="A Generated Issue",
            series="Fixture Series",
            number=2,
            manga="YesAndRightToLeft",
            pages=2,
        ).encode(),
    }
    with ZipFile(dest / "nested.cbz", "w") as archive:
        for name, data in entries.items():
            archive.writestr(ZipInfo(name), data, compress_type=ZIP_DEFLATED)
        archive.writestr(ZipInfo("__MACOSX/Issue/._2.png"), b"metadata")

    for name, data in entries.items():
        path = scratch / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(data)
        os.utime(path, (1_704_067_200, 1_704_067_200))
    for name, mode in [("ordinary.cbr", "-s-"), ("solid.cbr", "-s")]:
        archive = scratch / name
        subprocess.run(
            [
                "rar",
                "a",
                "-idq",
                "-ma5",
                "-m5",
                "-mt1",
                "-ds",
                mode,
                str(archive),
                *entries,
            ],
            cwd=scratch,
            check=True,
        )
        shutil.copyfile(archive, dest / name)

    # Small valid inputs for tests that inject a limit of 8 entries or 4096 pixels.
    with ZipFile(dest / "low-limit.cbz", "w") as archive:
        for number in range(1, 10):
            archive.writestr(ZipInfo(f"{number}.png"), page(number, (65, 65)))


def image_formats_comic(dest):
    # Page 2 is the first page shown, but an orange JPEG at index 1 is the
    # ComicInfo cover. The rest are portrait pages that can pair in RTL.
    pages = [
        ("10.jpg", "JPEG", "#f47922"),
        ("2.png", "PNG", "#4b2179"),
        ("11.jpeg", "JPEG", "#739d3b"),
        ("12.gif", "GIF", "#1a48cb"),
        ("13.webp", "WEBP", "#c2a615"),
        ("14.avif", "AVIF", "#6ab8ca"),
        ("15.bmp", "BMP", "#c33b6d"),
    ]
    with ZipFile(dest / "image-formats.cbz", "w") as archive:
        for name, format_name, color in pages:
            image = Image.new("RGB", (96, 176), color)
            ImageDraw.Draw(image).text((5, 5), name, fill="white")
            with io.BytesIO() as out:
                image.save(out, format=format_name)
                archive.writestr(ZipInfo(f"Story/Pages/{name}"), out.getvalue(), compress_type=ZIP_DEFLATED)
        archive.writestr(
            ZipInfo("ComicInfo.xml"),
            """<ComicInfo><Title>Image Formats</Title><Manga>YesAndRightToLeft</Manga>
<Pages><Page Image="1" Type="FrontCover"/></Pages></ComicInfo>""",
        )


def main():
    epub2_ncx_only(DEST)
    epub3(DEST, "epub3.epub", title="An EPUB 3 Fixture", author="Ada Fixture")
    fixed_layout(DEST, "fixed-layout.epub", title="A Fixed Layout Fixture", pages=3)
    fixed_layout_epub2(DEST)
    scripted_epub(DEST)
    typography_epub(DEST)
    epub3_fidelity(DEST)
    image_formats_comic(DEST)
    with TemporaryDirectory() as directory:
        scratch = Path(directory)
        comics(DEST, scratch)
        make_pdf_fixtures(scratch, reader_smoke=True)
        for filename in ("field-guide.pdf", "rotated-scan.pdf"):
            shutil.copyfile(scratch / filename, DEST / filename)


if __name__ == "__main__":
    main()
