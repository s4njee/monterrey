"""Rebuild the synthetic R2 comic fixtures with Pillow, 7-Zip and RAR."""
import io
import os
from pathlib import Path
import shutil
import subprocess
import tarfile
from tempfile import TemporaryDirectory
from zipfile import ZipFile, ZipInfo, ZIP_DEFLATED

from PIL import Image, ImageDraw

ROOT = Path(__file__).resolve().parent / "comics"


def picture(size, color, format, text):
    image = Image.new("RGB", size, color)
    ImageDraw.Draw(image).text((5, 5), text, fill="white")
    out = io.BytesIO()
    image.save(out, format=format)
    return out.getvalue()


def main():
    ROOT.mkdir(exist_ok=True)
    pages = [
        ("1.png", (160, 240), "#743dae"),
        ("2.png", (200, 340), "#a83922"),
        ("3.png", (640, 240), "#236a55"),
        ("10.png", (200, 340), "#654ba3"),
        ("11.png", (200, 340), "#236095"),
    ]
    with TemporaryDirectory() as temp:
        temp = Path(temp)
        for name, size, color in pages:
            file = temp / name
            file.write_bytes(picture(size, color, "PNG", name))
            os.utime(file, (1767225600, 1767225600))
        names = [name for name, _, _ in pages]
        for name in ("Issue 2.cb7", "Issue 30.cbr"):
            dest = temp / name
            command = (["7z", "a", "-t7z", "-m0=lzma2", "-ms=on", "-mtc=off", "-mta=off", "-mtm=off", str(dest)]
                       if name.endswith("cb7") else ["rar", "a", "-idq", "-ma5", "-s", "-md1m", "-mt1", "-ds", str(dest)])
            subprocess.run(command + names, cwd=temp, check=True, stdout=subprocess.DEVNULL)
            shutil.copyfile(dest, ROOT / name)
        with tarfile.open(ROOT / "Issue 10.cbt", "w", format=tarfile.USTAR_FORMAT) as out:
            for name in reversed(names):
                data = (temp / name).read_bytes()
                entry = tarfile.TarInfo("Pages/" + name)
                entry.size = len(data)
                out.addfile(entry, io.BytesIO(data))
        folder = ROOT / "Issue 20"
        folder.mkdir(exist_ok=True)
        for name in names:
            shutil.copyfile(temp / name, folder / name)
        # Ordinary empty members exercise the entry-count limit without big payloads.
        many = temp / "many"
        many.mkdir()
        for n in range(8193):
            (many / f"page-{n:04}.png").touch()
        crowded = temp / "too-many.cb7"
        subprocess.run(["7z", "a", "-t7z", "-m0=lzma2", "-mtm=off", str(crowded), "*.png"], cwd=many,
                       check=True, stdout=subprocess.DEVNULL)
        shutil.copyfile(crowded, ROOT / "too-many.cb7")
    issues()
    with ZipFile(ROOT / "Formats.cbz", "w") as out:
        for name, size, color, fmt in [
            ("1.avif", (2000, 3200), "#6ab8ca", "AVIF"),
            ("2.bmp", (1600, 2600), "#c33b6d", "BMP"),
            ("3.tiff", (64, 64), "#444444", "TIFF"),
            ("4.png", (96, 176), "#bd753e", "PNG"),
        ]:
            out.writestr(ZipInfo(name), picture(size, color, fmt, name), ZIP_DEFLATED)



def issues():
    """issues.cbr: a solid RAR of two dated issue folders, listed as two books (PAR-1)."""
    with TemporaryDirectory() as temp:
        temp = Path(temp)
        names = ["Thor v1/200408 Thor v1 001/1.png", "Thor v1/200408 Thor v1 001/2.png", "Thor v1/200409 Thor v1 002/1.png"]
        for i, name in enumerate(names):
            file = temp / name
            file.parent.mkdir(parents=True, exist_ok=True)
            file.write_bytes(picture((60 + 20 * i, 90), "#236a55", "PNG", str(i)))
            os.utime(file, (1767225600, 1767225600))
        dest = temp / "issues.cbr"
        subprocess.run(["rar", "a", "-idq", "-ma5", "-s", "-md1m", "-mt1", "-ds", str(dest)] + names,
                       cwd=temp, check=True, stdout=subprocess.DEVNULL)
        shutil.copyfile(dest, ROOT.parent / "issues.cbr")


if __name__ == "__main__":
    main()
