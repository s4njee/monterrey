# The difficult books

`make sample-library` writes these into `tools/sample-library/books`, beside a few novels from
Standard Ebooks. `make_fixtures.py` draws them itself, so nobody else's text or pictures are in
them. They are the reference library for trying a change or a release (B2.5): open the ones it
touches, in each client, and look for what's written here.

## Books with flowing text

| File | Title | Look for |
|---|---|---|
| `poetry.epub` | Lines and Stanzas | A verse line too long for the page wraps with its second half set in. Lines the poet set in stay set in, and the gap inside a line stays. No stanza is split when it fits on the next page. |
| `footnotes-epub2.epub` | Notes the Old Way | Notes marked only as small raised links, as before EPUB 3. A tap shows the note, or goes to it and **Back** returns to the same sentence. |
| `notes-and-links.epub` | Notes and Links | EPUB 3 notes open over the page. Links to other chapters go there and back. |
| `vertical-japanese.epub` | 縦書きの見本 | Columns run down the page, from right to left. The next page is on the left. Small readings sit beside their characters, and 「」、。 are the upright forms. |
| `greek-and-cyrillic.epub` | Ἑλληνικά и кириллица | Every accent and breathing mark is there, in each reading font, with no boxes and no letters from another font. Serbian and Bulgarian letters differ from Russian ones only where the font has them. |
| `rtl-arabic.epub` | كتاب تجريبي | Letters join, lines start on the right, and the next page is on the left. |
| `undeclared-rtl.epub` | ספר לדוגמה | Hebrew that never says which way its pages go. The next page is still on the left. |
| `textbook-features.epub` | Textbook Features | The picture opens full screen on a tap, and closing it keeps the page. The drawing and its caption show. The 14-column table and the long line of code scroll sideways inside the page. Formulas, in a line and on their own, are formulas. The sidebar has its border. |
| `printed-pages.epub` | Printed Pages | The printed edition's page numbers, in the footer and in **Go to page**. |
| `sections-one-file.epub` | Sections in One File | Each entry in the contents goes to its own heading, not to the top of the file. |
| `epub2-ncx-only.epub` | An EPUB 2 Fixture | The old kind of contents is read. |
| `with-cover.epub`, `no-cover.epub` | A Book With / Without a Cover | The cover, or one drawn from the title. |

## Books with fixed pages

| File | Title | Look for |
|---|---|---|
| `picture-book.epub` | A Fox in the Grass | The cover is alone, then two pages show side by side when the screen is wide. |
| `manga-fixed-layout.epub` | Manga Fixture: Fixed Layout | The same, from right to left. |
| `two-column.pdf` | Eleven Winters on the Estuary | It can be read on a phone, zoomed to a column. As flowing text, the first column ends before the second begins. |
| `scanned.pdf` | The Harbour Ledger | Pages that are only pictures. Nothing can be selected or searched until an admin has the text recognised. Cropping the margins copes with the crooked pages. |
| `field-guide.pdf` | A Small Field Guide | The contents have levels, and entries go to their pages. |
| `page-labels.pdf` | Page Labels | Pages are called what's printed on them: i, ii, iii, then 1. |
| `untitled.pdf` | untitled | Named after its file, not after the word processor's title. One page lies on its side. |

## Comics

| File | Title | Look for |
|---|---|---|
| `Comics/webtoon.cbz` | The Long Way Down | One strip without seams between its pictures, scrolled down. |
| `Comics/manga-spreads.cbz` | Across the Gutter | From right to left. The double page saved as one picture fills both sides, and the one saved as two halves meets in the middle, the right half first. |
| `Comics/manga-rtl.cbz` | Right to Left | The next page is on the left. |
| `Comics/stored.cb7` | Packed by 7-Zip | It opens like any other. |
| `Comics/Sample Series/` | Sample Series | One series of two. The second has no details of its own, folders inside, and page 10 after page 2. |

## Files no reader can open

`Books/Fixtures/Broken`, `Books/Fixtures/corrupt.epub` and `Comics/Broken`. A scan lists each with
its reason and carries on, and every client says what's wrong with the file. `wide-page.cbz` is the
exception: it opens, with a second page 20,000 pixels wide.

## What reads them by itself

| Check | Where |
|---|---|
| Pictures of the reading settings, in every font | `web/e2e/settings-pictures.mjs` |
| The place stays where it was | `web/e2e/place-holds.mjs`, `app/test/reader_page_test.dart` |
| Phone and tablet browsers | `web/e2e/touch.mjs` |
| The server and the desktop agree on each EPUB | `desktop/core/tests/manifest_parity.rs` |
| Pictures of the app's screens | `app/test/screens_golden_test.dart`, from `record_screens.py` |

`make browser-test` and `make parity-test` run the first four, and CI does on every pull request, with
the phone and tablet checks in WebKit too. They need a server: `tools/with-test-server.sh SERVER_BINARY
COMMAND` starts one with these books, runs the command and clears up.
