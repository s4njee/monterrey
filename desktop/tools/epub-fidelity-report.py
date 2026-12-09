"""Check paired screenshot results without comparing window chrome pixel for pixel."""

import json
import struct
import sys
from pathlib import Path


out = Path(sys.argv[1])
rows = [json.loads(line) for line in (out / "results.ndjson").read_text().splitlines()]
surfaces = ("desktop", "web")
exact = {
    "composition": ("rtl", "inlineDirection", "inlineSvg"),
    "vertical": ("mode",),
    "footnote": ("fragment", "text"),
    "fixed": ("artwork", "source", "caption"),
}
results = {(row["surface"], row["scenario"]): row for row in rows}
assert len(rows) == len(results) == 8, "Expected one screenshot of each scenario on each surface"
engines = {row["engine"] for row in rows}
assert len(engines) == 1, f"Cannot compare different engines in one run: {engines}"

for scenario, fields in exact.items():
    desktop, web = (results[surface, scenario] for surface in surfaces)
    for field in fields:
        assert desktop[field] == web[field], f"{scenario}: {field} differs: {desktop[field]} != {web[field]}"
    if scenario == "composition":
        for row in (desktop, web):
            width, height = row["externalSvg"]
            assert abs(width / height - 144 / 84) < 0.03, "Linked SVG was stretched"
    for surface in surfaces:
        with (out / f"{surface}-{scenario}.png").open("rb") as screenshot:
            header = screenshot.read(24)
        assert header[:8] == b"\x89PNG\r\n\x1a\n" and header[12:16] == b"IHDR", "Missing WebKit PNG snapshot"
        width, height = struct.unpack(">II", header[16:24])
        assert width >= 640 and height >= 640, "Snapshot does not contain the reader viewport"

print(f"FIDELITY_PASS WebKitGTK {engines.pop()}, desktop and HTTP web, 8 screenshots")
