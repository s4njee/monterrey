#!/usr/bin/env python3
"""Records a server's answers for the pictures of the app's screens (B2.6).

The app's screen goldens (app/test/screens_golden_test.dart) draw each page
from real answers, so that they show what a reader sees without a server. This
gives a new test server's reader some books begun, finished, highlighted and
listed, always on the same dates, and saves what the app asks for:

    make app-screens

which runs it through tools/with-test-server.sh. Record again when an answer's
shape changes, then the pictures with `make app-goldens`. Only the Python
standard library is used.
"""
import base64
import datetime
import json
import os
import sys
import urllib.error
import urllib.request

SERVER = os.environ["MONTERREY_TEST_SERVER"]
token = None

# Books in scripts that the app's fonts don't cover would show as boxes, and
# the machine's own fonts would decide the picture.
HIDDEN = {"縦書きの見本", "كتاب تجريبي", "ספר לדוגמה", "untitled", "wide-page"}


def at(day, hour=12):
    """A moment on a day of the pictures' year, in milliseconds."""
    month, date = day
    moment = datetime.datetime(2026, month, date, hour, tzinfo=datetime.timezone.utc)
    return int(moment.timestamp() * 1000)


def ask(method, path, data=None):
    request = urllib.request.Request(SERVER + path, method=method)
    if data is not None:
        request.data = json.dumps(data).encode()
        request.add_header("Content-Type", "application/json")
    if token:
        request.add_header("Authorization", f"Bearer {token}")
    try:
        with urllib.request.urlopen(request) as answer:
            body = answer.read()
            if "json" in (answer.headers.get("Content-Type") or ""):
                return json.loads(body)
            return body
    except urllib.error.HTTPError as error:
        sys.exit(f"{method} {path}: {error.code} {error.read().decode()}")


def main(output):
    global token
    signed_in = ask("POST", "/api/auth/login", {
        "username": os.environ["MONTERREY_TEST_USER"],
        "password": os.environ["MONTERREY_TEST_PASSWORD"],
        "client": "device", "deviceName": "iPad mini", "platform": "ios",
    })
    token = signed_in["token"]
    listing = ask("GET", "/api/books?limit=200")["items"]
    ask("POST", "/api/admin/books/hide",
        {"books": [b["id"] for b in listing if b["title"] in HIDDEN], "hidden": True})
    books = {b["title"]: b["id"] for b in listing if b["title"] not in HIDDEN}

    def book(title):
        return "/api/books/" + books[title]

    def progress(title, day, part, href, position):
        ask("PUT", book(title) + "/progress", {
            "locator": {"href": href, "type": "application/xhtml+xml",
                        "locations": {"position": position, "progression": 0.5, "totalProgression": part}},
            "totalProgression": part, "updatedAt": at(day)})

    # What has been read, and when.
    for title, day, part, position in [("Textbook Features", (12, 20), 0.62, 3),
                                       ("A Fox in the Grass", (12, 18), 0.3, 3),
                                       ("Eleven Winters on the Estuary", (12, 12), 0.25, 1),
                                       ("Sample Series #2", (12, 21), 0.4, 2)]:
        ask("PUT", book(title) + "/state", {"status": "reading", "opened": True, "updatedAt": at(day, 9)})
        progress(title, day, part, "page", position)
    for title, day in [("Notes and Links", (11, 30)), ("Sample Series #1: The First One", (12, 5)),
                       ("A Small Field Guide", (3, 14)), ("Lines and Stanzas", (7, 2))]:
        ask("PUT", book(title) + "/state", {"status": "finished", "updatedAt": at(day)})
        ask("PUT", book(title) + "/readings/r1",
            {"startedAt": at((day[0], 1)), "finishedAt": at(day), "updatedAt": at(day)})
    for title in ["The Harbour Ledger", "A Book With a Cover"]:
        ask("PUT", book(title) + "/state", {"status": "want", "updatedAt": at((12, 1))})
    ask("PUT", book("Notes and Links") + "/review",
        {"rating": 4, "text": "Short, and the notes are worth following.", "updatedAt": at((11, 30), 13)})
    for n in range(24):
        day = datetime.date(2026, 1 + n % 12, 1 + n % 20)
        ask("PUT", f"{book('Textbook Features')}/sessions/s{n}",
            {"day": day.isoformat(), "seconds": 900 + 240 * (n % 7), "pages": 12 + n % 5})
    ask("PUT", "/api/me/items/goal/2026", {"value": {"books": 12}, "updatedAt": at((1, 1))})

    # What has been kept.
    def highlight(title, name, day, text, color, note="", tags=()):
        ask("PUT", f"{book(title)}/highlights/{name}", {
            "color": color, "note": note, "tags": list(tags), "updatedAt": at(day),
            "locator": {"href": "c1.xhtml", "type": "application/xhtml+xml",
                        "locations": {"position": 1, "progression": 0.2, "totalProgression": 0.1},
                        "text": {"highlight": text}}})

    highlight("Notes and Links", "h1", (11, 28), "The first note is a short one.", "paper",
              "Compare with the printed edition.", ["editions"])
    highlight("Notes and Links", "h2", (11, 29), "A link goes to another chapter and back again.", "sage")
    highlight("Textbook Features", "h3", (12, 19), "The table shows what each season brought.", "rose",
              "For Thursday.", ["class"])
    for page, day in [(2, (12, 20)), (4, (12, 21))]:
        ask("PUT", f"{book('Sample Series #2')}/marks/m{page}", {
            "kind": "bookmark", "note": "", "createdAt": at(day), "updatedAt": at(day),
            "locator": {"href": str(page), "type": "image/png", "locations": {"position": page}}})
    for word, meaning, day in [("estuary", "the wide mouth of a river, where the tide comes in", (12, 11)),
                               ("ledger", "a book of accounts", (12, 12))]:
        ask("PUT", f"{book('Eleven Winters on the Estuary')}/words/{word}", {
            "word": word, "meaning": meaning, "sentence": f"The {word} was quiet that winter.", "language": "en",
            "box": 1, "due": at((12, 13)), "createdAt": at(day), "updatedAt": at(day)})
    for title in ["A Fox in the Grass", "Lines and Stanzas"]:
        ask("PUT", book(title) + "/collection", {"name": "To read aloud", "updatedAt": at((12, 2))})
    reading_list = ask("POST", "/api/lists", {"name": "Winter evenings", "entries": [
        {"bookId": books["A Fox in the Grass"]}, {"bookId": books["Lines and Stanzas"]},
        {"series": "Paper Garden", "number": "12", "year": "1994"}]})
    series = next(s for s in ask("GET", "/api/series?limit=50")["items"] if s["name"] == "Sample Series")

    paths = ["/api/me", "/api/me/kindle", "/api/me/settings", "/api/me/devices", "/api/me/tracker", "/api/me/private",
             "/api/fonts", "/api/dictionaries", "/api/libraries", "/api/home", "/api/home/shelves", "/api/lists",
             f"/api/lists/{reading_list['id']}", f"/api/series/{series['id']}", "/api/me/items?kind=goal",
             "/api/me/items?kind=colors", "/api/me/items?kind=reading&deleted=1", "/api/me/stats?year=2026&zone=UTC",
             "/api/sync?since=0&marks=1&words=1&diary=1", "/api/books?sort=recent&limit=36", "/api/books/decades",
             "/api/browse/author?limit=500", *(f"/api/books/{id}" for id in books.values())]
    for title in ["Textbook Features", "Notes and Links"]:
        paths += [book(title) + "/next", book(title) + "/progress", book(title) + "/koreader"]
    answers = {path: ask("GET", path) for path in paths}

    # The pages bookmarked, and the covers they name.
    for page in (1, 3):
        path = f"{book('Sample Series #2')}/pages/{page}?w=160"
        answers[path] = {"base64": base64.b64encode(ask("GET", path)).decode()}
    pages = [books[title] for title in ["Textbook Features", "Notes and Links", "Sample Series #1: The First One"]]

    def covers(value):
        if isinstance(value, dict):
            value = list(value.values())
        if isinstance(value, list):
            for item in value:
                yield from covers(item)
        elif isinstance(value, str) and value.startswith("/api/") and "/cover" in value:
            # Large covers are only seen on a book's or series' own page.
            if "size=md" not in value or any(id in value for id in pages):
                yield value

    for path in sorted({c for answer in list(answers.values()) for c in covers(answer)}):
        answers[path] = {"base64": base64.b64encode(ask("GET", path)).decode()}
    with open(output, "w", encoding="utf-8") as out:
        json.dump({"books": books, "list": reading_list["id"], "series": series["id"], "answers": answers},
                  out, ensure_ascii=False, indent=1, sort_keys=True)
        out.write("\n")
    print(f"{len(answers)} answers, {os.path.getsize(output) // 1024} KB")

if __name__ == "__main__":
    main(sys.argv[1])
