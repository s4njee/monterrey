# Desktop quotes and the book sidebar

The reader window has a collapsible sidebar with **Pages**, **Quotes**, and
**Notes**, and **Bookmarks**. Pages shows a vertical thumbnail strip for PDFs and comics and
linked reading positions for EPUBs. Reflowable EPUBs do not have fixed print
pages. Only pages near the visible part of the sidebar render thumbnails.

Select text in an EPUB or on one PDF page, right-click the selection, and
choose **Quote**. The passage is highlighted and appears under **Quotes**.
Choose the quote to jump back to it, or use **Remove…** to remove the quote
and highlight. Selectable PDF text is required. Image-only pages and comics
do not gain OCR.

Choose **Add note** from a text selection’s context menu, or open **Notes**
and choose **Note on this page**. Page notes can be assigned to another page
number before saving, including in comics and scans. Select a saved note to
return to its passage or page. Edit, remove, or export notes to Markdown from
the sidebar. Existing synced EPUB annotations stay available from
**Notes → View existing notes**. **Bookmarks** saves multiple reading positions
for the same book. Bookmarks and page notes are marks, which sync (`PUT /api/books/<id>/marks/<mark-id>`);
quotes and the notes on text stay on this computer.

## Storage

`quotes.sqlite3` sits inside the active desktop profile. SQLite enables
foreign keys on every connection.

| Table | Purpose |
| --- | --- |
| `books` | One row per edition, identified by format and the same content fingerprint the library and server use. Renaming, moving, or linking the same file does not orphan its quotes. |
| `quotes` | Saved text, a format-specific locator, creation time, and a deletion marker, keyed by book and quote ID. A foreign key connects every quote to its book. |
| `notes` | Note body, a selected-text target (page notes from earlier versions become marks), timestamps, and a deletion marker, keyed by the same book identity. Notes do not require an existing quote. |

EPUB locators retain the chapter and the selected text with its surrounding
context. PDF locators identify a page and the start and end offsets in its
text layer so a zoom or fit change does not move the highlight onto different
words. Removing a file from the library does not erase its quotes. A changed
edition is a different book rather than an automatic re-anchor to new text.

Quotes and the notes on text stay on the device and are included in library backup and restore.
Existing plain EPUB highlights appear under Quotes without overwriting the
legacy reading state. Existing notes and the server's annotation sync format
are preserved as-is.

The [desktop smoke](tools/quotes-smoke.js) checks right-click saving, visible
highlights, navigation, and reopening for both supported text formats. The
[SQLite integration tests](core/tests/quotes.rs) also cover book identity,
legacy annotation migration, and backup and restore.
The [Notes smoke](tools/book-notes-smoke.js) covers selection and page notes,
navigation, editing, removal, and restart. The [Notes integration test](core/tests/notes.rs)
also checks the SQLite upgrade and backup merging.
