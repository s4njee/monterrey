"""Writes the made-up books that compare.mjs measures Cafe and Kavita on.

Usage: python3 -I make_library.py DEST [COMICS] [EPUBS]      (1,000 of each)

DEST/Comics: a folder for each series of ten, CBZ files of 20 JPEG pages of 1600x2400, with ComicInfo.xml.
DEST/Books:  a folder for each series of five, EPUBs of 20 chapters and 60,000 words, with a cover.
Every book's names are its own, and the same numbers always give the same books.

1,000 of each take 16 GB. Requires Pillow (`python3 -m pip install pillow`).
"""

import io
import os
import random
import sys
import zipfile
from concurrent.futures import ProcessPoolExecutor

from PIL import Image, ImageDraw, ImageFilter

PAGES = 20
CHAPTERS = 20
WORDS = 60_000
# Twice as many pictures as a comic has pages, so that no comic shows one twice.
PICTURES = 2 * PAGES


def picture(seed):
    """A comic page: panels, flat colours, ink lines and some paper grain."""
    r = random.Random(seed)
    grain = Image.frombytes("L", (1600, 2400), r.randbytes(1600 * 2400)).filter(ImageFilter.GaussianBlur(1.2))
    page = Image.new("RGB", (1600, 2400), "#f4efe4")
    d = ImageDraw.Draw(page)
    y = 60
    while y < 2200:
        h = r.randint(420, 760)
        x = 60
        while x < 1400:
            w = r.randint(420, 1480)
            box = (x, y, min(x + w, 1540), min(y + h, 2340))
            if box[2] - box[0] > 80:
                d.rectangle(box, fill=tuple(r.randint(60, 230) for _ in range(3)), outline="black", width=8)
                for _ in range(60):
                    x1, y1 = r.randint(box[0], box[2]), r.randint(box[1], box[3])
                    x2, y2 = r.randint(box[0], box[2]), r.randint(box[1], box[3])
                    if r.random() < 0.3:
                        d.ellipse((min(x1, x2), min(y1, y2), max(x1, x2), max(y1, y2)), fill=tuple(r.randint(40, 250) for _ in range(3)), outline="black", width=5)
                    else:
                        d.line((x1, y1, x2, y2), fill="black", width=r.randint(2, 7))
            x += w + 40
        y += h + 40
    page = Image.blend(page, Image.merge("RGB", (grain,) * 3), 0.08)
    out = io.BytesIO()
    page.save(out, "JPEG", quality=85)
    return out.getvalue()


def words(count, r, vocabulary):
    # Squared, so that some words are common, as in a real book.
    return [vocabulary[int(r.random() ** 2 * len(vocabulary))] for _ in range(count)]


def vocabulary():
    r = random.Random(1)
    syllables = [a + b for a in "bcdfghjklmnprstvw" for b in ("a", "e", "i", "o", "u", "an", "er", "in", "ol", "us")]
    return sorted({"".join(r.choices(syllables, k=r.choice((1, 2, 2, 3)))) for _ in range(20_000)}, key=lambda w: (len(w), w))


def comic(dest, i, pictures):
    series, number = f"Comic Series {i // 10 + 1:03}", i % 10 + 1
    r = random.Random(f"comic {i}")
    folder = os.path.join(dest, "Comics", series)
    os.makedirs(folder, exist_ok=True)
    with zipfile.ZipFile(os.path.join(folder, f"{series} #{number:03}.cbz"), "w", zipfile.ZIP_STORED) as z:
        for n, data in enumerate(r.sample(pictures, PAGES), 1):
            z.writestr(f"{n:03}.jpg", data)
        z.writestr("ComicInfo.xml", f'<?xml version="1.0"?><ComicInfo><Title>Issue {i + 1}</Title><Series>{series}</Series><Number>{number}</Number>'
                   f"<Writer>Writer {i // 25 + 1}</Writer><Year>{1960 + i % 60}</Year><PageCount>{PAGES}</PageCount></ComicInfo>", zipfile.ZIP_DEFLATED)


def epub(dest, i, pictures, vocab):
    series, number = f"Book Series {i // 5 + 1:03}", i % 5 + 1
    r = random.Random(f"epub {i}")
    title = f"{' '.join(words(2, r, vocab)).title()} {i + 1}"
    folder = os.path.join(dest, "Books", series)
    os.makedirs(folder, exist_ok=True)
    with zipfile.ZipFile(os.path.join(folder, f"{title}.epub"), "w", zipfile.ZIP_DEFLATED) as z:
        z.writestr("mimetype", "application/epub+zip", zipfile.ZIP_STORED)
        z.writestr("META-INF/container.xml", '<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles>'
                   '<rootfile full-path="book.opf" media-type="application/oebps-package+xml"/></rootfiles></container>')
        items = spine = toc = ""
        for c in range(1, CHAPTERS + 1):
            text = words(WORDS // CHAPTERS, r, vocab)
            paragraphs = "".join(f"<p>{' '.join(text[k:k + 80]).capitalize()}.</p>" for k in range(0, len(text), 80))
            z.writestr(f"c{c}.xhtml", f'<html xmlns="http://www.w3.org/1999/xhtml"><head><title>Chapter {c}</title></head><body><h1>Chapter {c}</h1>{paragraphs}</body></html>')
            items += f'<item id="c{c}" href="c{c}.xhtml" media-type="application/xhtml+xml"/>'
            spine += f'<itemref idref="c{c}"/>'
            toc += f'<li><a href="c{c}.xhtml">Chapter {c}</a></li>'
        z.writestr("nav.xhtml", '<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><head><title>Contents</title></head>'
                   f'<body><nav epub:type="toc"><ol>{toc}</ol></nav></body></html>')
        z.writestr("cover.jpg", pictures[r.randrange(len(pictures))], zipfile.ZIP_STORED)
        z.writestr("book.opf", '<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/">'
                   f'<dc:identifier id="id">urn:made-up:{i}</dc:identifier><dc:title>{title}</dc:title><dc:creator>Author {i // 10 + 1}</dc:creator><dc:language>en</dc:language>'
                   f'<dc:description>{" ".join(words(60, r, vocab))}</dc:description><meta property="dcterms:modified">2026-01-01T00:00:00Z</meta>'
                   f'<meta name="calibre:series" content="{series}"/><meta name="calibre:series_index" content="{number}"/><meta name="cover" content="cover"/></metadata>'
                   '<manifest><item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/><item id="cover" href="cover.jpg" media-type="image/jpeg" properties="cover-image"/>'
                   f"{items}</manifest><spine>{spine}</spine></package>")


def some(dest, make, numbers, pictures, vocab):
    for i in numbers:
        comic(dest, i, pictures) if make == "comics" else epub(dest, i, pictures, vocab)


def main():
    if not 2 <= len(sys.argv) <= 4:
        sys.exit(__doc__)
    dest = sys.argv[1]
    comics, epubs = (int(n) for n in (sys.argv[2:] + ["1000", "1000"][len(sys.argv) - 2:]))
    if os.path.exists(dest) and os.listdir(dest):
        sys.exit(f"{dest} isn't empty")
    with ProcessPoolExecutor() as pool:
        pictures = list(pool.map(picture, range(PICTURES)))
        vocab = vocabulary()
        jobs = [pool.submit(some, dest, kind, range(at, min(at + 50, count)), pictures, vocab)
                for kind, count in (("comics", comics), ("epubs", epubs)) for at in range(0, count, 50)]
        for job in jobs:
            job.result()
    print(f"{comics} comics and {epubs} EPUBs in {dest}")


if __name__ == "__main__":
    main()
