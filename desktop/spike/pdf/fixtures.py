"""Create the PDF spike fixtures in the requested scratch directory."""

import io
import random
import shutil
import sys
import zlib
from pathlib import Path

from PIL import Image, ImageDraw

sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "tools/sample-library"))
sys.dont_write_bytecode = True
from make_fixtures import pdf_field_guide, pdf_untitled


def images_pdf(path, images):
    pages = []
    contents = []
    pictures = []
    page_ids = []

    def stream(dictionary, data):
        return f"<< {dictionary} /Length {len(data)} >>\nstream\n".encode() + data + b"\nendstream"

    for number, (width, height, color_space, encoding, data) in enumerate(images, 1):
        page_id = 3 * number
        page_ids.append(f"{page_id} 0 R")
        extra = "/Rotate 90 /CropBox [0 0 400 480] /UserUnit 2" if number == 2 else ""
        pages.append((page_id, (f"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 600 800] {extra} "
                        f"/Resources << /XObject << /Im0 {page_id + 1} 0 R >> >> "
                        f"/Contents {page_id + 2} 0 R >>").encode()))
        contents.append((page_id + 2, stream("", b"q 400 0 0 480 0 0 cm /Im0 Do Q")))
        pictures.append((page_id + 1, stream(f"/Type /XObject /Subtype /Image /Width {width} /Height {height} "
                                            f"/BitsPerComponent 8 /ColorSpace /{color_space} /Filter /{encoding}", data)))

    root = f"<< /Type /Pages /Kids [{' '.join(page_ids)}] /Count {len(page_ids)} >>".encode()
    objects = [(1, b"<< /Type /Catalog /Pages 2 0 R >>"), (2, root), *pages, *contents, *pictures]
    with path.open("wb") as out:
        out.write(b"%PDF-1.4\n%\xe2\xe3\xcf\xd3\n")
        offsets = [0] * len(objects)
        for number, body in objects:
            offsets[number - 1] = out.tell()
            out.write(f"{number} 0 obj\n".encode() + body + b"\nendobj\n")
        xref = out.tell()
        out.write(f"xref\n0 {len(objects) + 1}\n0000000000 65535 f \n".encode())
        for offset in offsets:
            out.write(f"{offset:010d} 00000 n \n".encode())
        out.write(f"trailer\n<< /Size {len(objects) + 1} /Root 1 0 R >>\nstartxref\n{xref}\n%%EOF\n".encode())


def large_scan(path):
    noise = random.Random(2718)
    images = ((1024, 1024, "DeviceGray", "FlateDecode", zlib.compress(noise.randbytes(1024 * 1024), level=1))
              for _ in range(48))
    images_pdf(path, images)


def main(directory, reader_smoke):
    directory.mkdir(parents=True, exist_ok=True)
    pdf_field_guide(directory)
    page = Image.new("RGB", (400, 480), "white")
    ink = ImageDraw.Draw(page)
    ink.rectangle((12, 15, 380, 460), fill="#1d3141")
    ink.text((20, 100), "JPX scan for the PDF spike", fill="white")
    with io.BytesIO() as encoded:
        page.save(encoded, format="JPEG2000")
        image = (400, 480, "DeviceRGB", "JPXDecode", encoded.getvalue())

    if reader_smoke:
        images_pdf(directory / "rotated-scan.pdf", [image, image])
        pdf_untitled(directory)
        (directory / "untitled.pdf").rename(directory / "untitled.PDF")
        (directory / "corrupt.pdf").write_bytes(b"%PDF-1.4\n1 0 obj\n<< /Type /Catalog")
        (directory / "empty.pdf").touch()
        shutil.copyfile(Path(__file__).with_name("testdata") / "locked.pdf", directory / "locked.pdf")
        return

    images_pdf(directory / "scan.pdf", [image])

    large_scan(directory / "large.pdf")


if __name__ == "__main__":
    main(Path(sys.argv[1]), "--reader" in sys.argv[2:])
