#!/usr/bin/env python3
"""Refresh the offline family index, without bundling any font binaries."""
import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
from pathlib import Path
import re
import unicodedata
from urllib.parse import quote
from urllib.request import Request, urlopen

TREES = "https://api.github.com/repos/google/fonts/git/trees/"
FAMILIES = "https://fonts.google.com/metadata/fonts"
MAX_BYTES = 12 << 20
OUTPUT = Path(__file__).resolve().parents[1] / "core" / "src" / "google-fonts.json"


def fetch(url):
    with urlopen(Request(url, headers={"User-Agent": "Monterrey-font-index"}), timeout=45) as response:
        return json.load(response)


def key(value):
    ascii_name = unicodedata.normalize("NFKD", value).encode("ascii", "ignore").decode()
    return re.sub(r"[^a-z0-9]", "", ascii_name.casefold())


def index(ref):
    with ThreadPoolExecutor() as threads:
        names = threads.submit(fetch, FAMILIES)
        root = fetch(TREES + quote(ref, safe=""))
        trees = {
            entry["path"]: threads.submit(fetch, TREES + entry["sha"] + "?recursive=1")
            for entry in root["tree"] if entry["path"] in {"ofl", "apache", "ufl"}
        }
        # Name spelling comes from the public Google Fonts site. Every downloadable
        # file is matched to Google's source tree and pinned to its commit.
        families = names.result()["familyMetadataList"]
        paths = {}
        for license_type, future in trees.items():
            tree = future.result()
            if tree["truncated"]:
                raise ValueError(f"Truncated source tree for {license_type}")
            for entry in tree["tree"]:
                path = entry["path"]
                if entry["type"] != "blob" or path.count("/") != 1:
                    continue
                folder, name = path.split("/")
                if not name.lower().endswith((".ttf", ".otf")) or not 0 < entry["size"] <= MAX_BYTES:
                    continue
                paths.setdefault(folder, []).append((license_type, folder, name, entry["size"]))

    fonts = []
    seen = set()
    for data in families:
        if not data.get("isOpenSource"):
            continue
        name = data["family"]
        folder = key(name)
        options = paths.get(folder, [])
        if not options or folder in seen:
            continue
        seen.add(folder)

        def rank(item):
            stem = Path(item[2]).stem.split("[", 1)[0].casefold()
            # Prefer a variable upright file, then the regular static face.
            return (
                "italic" in stem or "oblique" in stem,
                "[" not in item[2],
                not (stem.endswith("-regular") or key(stem) == folder),
                item[2],
            )

        license_type, _, filename, size = min(options, key=rank)
        managed_id = "google-" + hashlib.sha256(folder.encode()).hexdigest()[:24]
        path = "/".join(quote(part, safe="") for part in (license_type, folder, filename))
        fonts.append([managed_id, name, path, size])
    if len(fonts) < 1000:
        raise ValueError(f"Expected the public catalog, only matched {len(fonts)} families")
    return {"rev": root["sha"], "fonts": sorted(fonts, key=lambda font: font[1].casefold())}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--ref", default="main", help="Google Fonts repository commit or branch")
    args = parser.parse_args()
    data = index(args.ref)
    encode = lambda value: json.dumps(value, ensure_ascii=False, separators=(",", ":"))
    rows = ",\n".join("    " + encode(font) for font in data["fonts"])
    OUTPUT.write_text('{"rev":' + encode(data["rev"]) + ',"fonts":[\n' + rows + "\n]}\n", encoding="utf-8")
    print(f"Wrote {len(data['fonts'])} Google Fonts families from {data['rev']}.")
