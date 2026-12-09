#!/usr/bin/env python3
"""Fill in AniList ids and cover URLs for design/manga-free.json (backlog-desktop.md MNG-2).

For each series without an `anilistId`, this asks AniList's public GraphQL API for the best
match and records its id, page, title and cover URL. Nothing is downloaded: the app fetches a
cover when it shows the card. Check every match while curating; doubtful ones get a `match`
note and the other candidates. To fix one, set `anilistPin` to the right AniList id, or
`anilistSearch` to another name to search for, and run it again.

    python3 tools/manga-covers.py            # series without an anilistId
    python3 tools/manga-covers.py --force    # look every series up again
    python3 tools/manga-covers.py --dry-run  # print matches, don't save

Only the series titles are sent to AniList. Its API is free for non-commercial use and allows
about 90 requests a minute; this stays under one a second.
"""

import argparse
import json
import re
import sys
import time
import unicodedata
import urllib.error
import urllib.request
from pathlib import Path

API = "https://graphql.anilist.co"
LIST = Path(__file__).resolve().parent.parent / "design" / "manga-free.json"
QUERY = """
query ($search: String, $id: Int) {
  Page(perPage: 5) {
    media(search: $search, id: $id, type: MANGA, sort: [SEARCH_MATCH, POPULARITY_DESC]) {
      id
      siteUrl
      format
      countryOfOrigin
      popularity
      title { romaji english native }
      synonyms
      coverImage { extraLarge large }
    }
  }
}
"""


def norm(s):
    s = unicodedata.normalize("NFKD", s or "").lower()
    return re.sub(r"[^a-z0-9]+", "", s)


def search(title, pin=None):
    """AniList's candidates for a title, or the pinned id, retrying when rate limited."""
    variables = {"id": pin} if pin else {"search": title}
    body = json.dumps({"query": QUERY, "variables": variables}).encode()
    for attempt in range(5):
        req = urllib.request.Request(API, data=body, headers={
            "Content-Type": "application/json",
            "Accept": "application/json",
            "User-Agent": "monterrey-manga-covers",
        })
        try:
            with urllib.request.urlopen(req, timeout=30) as res:
                return json.load(res)["data"]["Page"]["media"]
        except urllib.error.HTTPError as e:
            if e.code == 429:
                wait = int(e.headers.get("Retry-After", "60"))
                print(f"  rate limited, waiting {wait}s", file=sys.stderr)
                time.sleep(wait)
                continue
            raise
    raise RuntimeError(f"gave up on {title!r} after repeated rate limits")


def names(m):
    t = m["title"]
    return [t.get("english"), t.get("romaji"), t.get("native"), *(m.get("synonyms") or [])]


def pick(title, candidates):
    """The best candidate and a note when the match isn't clear-cut."""
    if not candidates:
        return None, "no match"
    # The search title without a bracketed alternative: "Case Closed (Detective Conan)".
    wanted = {norm(title), norm(re.sub(r"\s*\(.*?\)", "", title))}
    for alt in re.findall(r"\((.*?)\)", title):
        wanted.add(norm(alt))
    exact = [m for m in candidates if wanted & {norm(n) for n in names(m) if n}]
    # Prefer the serialised manga over a novel, one-shot or spin-off of the same name.
    exact.sort(key=lambda m: (m["format"] not in ("MANGA", None), -(m["popularity"] or 0)))
    if exact:
        best = exact[0]
        rivals = [m for m in exact[1:] if m["format"] == best["format"]]
        return best, ("other exact matches" if rivals else "")
    return candidates[0], "no exact title match"


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--force", action="store_true", help="look up series that already have an id")
    ap.add_argument("--dry-run", action="store_true", help="print matches without saving")
    args = ap.parse_args()

    doc = json.loads(LIST.read_text())
    changed = 0
    for s in doc["series"]:
        # anilistPin fixes the id by hand; anilistSearch searches by another name.
        pin = s.get("anilistPin")
        if s.get("anilistId") and not args.force and (not pin or s["anilistId"] == pin):
            continue
        query = s.get("anilistSearch") or s["title"]
        candidates = search(query, pin)
        best, note = pick(query, candidates)
        if pin and best:
            note = ""
        time.sleep(1.0)
        if best is None:
            s.update(anilistId=None, match="no match")
            print(f"?  {s['title']}: no match")
            continue
        shown = best["title"].get("english") or best["title"].get("romaji")
        s.update(
            anilistId=best["id"],
            anilistUrl=best["siteUrl"],
            anilistTitle=shown,
            cover=best["coverImage"].get("extraLarge") or best["coverImage"].get("large") or "",
        )
        s.pop("match", None)
        s.pop("alternatives", None)
        if note:
            s["match"] = note
            s["alternatives"] = [
                {"anilistId": m["id"], "title": m["title"].get("english") or m["title"].get("romaji"), "format": m["format"]}
                for m in candidates if m["id"] != best["id"]
            ]
        changed += 1
        print(f"{'?' if note else ' '}  {s['title']} → {shown} ({best['format']}, {best['id']}){'  [' + note + ']' if note else ''}")

    if args.dry_run:
        print(f"{changed} looked up; not saved (--dry-run)")
        return
    LIST.write_text(json.dumps(doc, indent=2, ensure_ascii=False) + "\n")
    print(f"{changed} looked up; saved {LIST}")


if __name__ == "__main__":
    main()
