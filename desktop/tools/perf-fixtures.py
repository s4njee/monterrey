"""Generate reproducible benchmarks without using private library files."""

import random
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory
from zipfile import ZipFile

from PIL import Image, ImageDraw

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'spike/pdf'))
from fixtures import large_scan


def make_comics(target):
    noise = random.Random(5006)
    with TemporaryDirectory() as directory:
        work = Path(directory)
        pages = []
        for n in range(1, 17):
            path = work / f'{n:02}.jpg'
            image = Image.frombytes('L', (1200, 1800), noise.randbytes(1200 * 1800))
            ink = ImageDraw.Draw(image)
            for y in (24, 612, 1200):
                ink.rectangle((24, y, 1175, y + 552), outline=35, width=7)
            ink.text((40, 80), f'Comic performance fixture · {n}', fill=250)
            image.save(path, quality=88)
            pages.append(path)
        with ZipFile(target / 'issue.cbz', 'w') as archive:
            for path in pages:
                archive.write(path, f'Pages/{path.name}')
        out = target / 'issue.cbr'
        out.unlink(missing_ok=True)
        subprocess.run(['rar', 'a', '-idq', '-ma5', '-s', '-md4m', '-m3', str(out),
                        *(path.name for path in pages)], check=True, cwd=work)


target = Path(sys.argv[1]).resolve()
target.mkdir(parents=True, exist_ok=True)
large_scan(target / 'scan.pdf')
make_comics(target)
