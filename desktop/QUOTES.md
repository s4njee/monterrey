# Desktop quotes and the book sidebar

The reader window has a collapsible sidebar with **Pages**, **Quotes**,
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
the sidebar. Removing a note leaves its words highlighted. **Notes → Search and filter**
lists the book's highlights by chapter and its page notes, with search, colours and tags. **Bookmarks** saves multiple
reading positions for the same book.

**Notes** in the library's header lists every book's highlights and notes, with search, filters by
book and colour, and **Export all**, a zip with a Markdown file for each book.

## What syncs

A quote is a highlight, and a note on words is a highlight with a note, the same as the app's and
the web's (`PUT /api/books/<id>/highlights/<highlight-id>`). Notes on pages and bookmarks are marks
(`PUT /api/books/<id>/marks/<mark-id>`). All of them sync for a book that is also on the server you're
signed in to. For any other book they stay on this computer. Each list says which it is.

## Storage

Highlights and marks are in `state.json` in the active desktop profile, and in library backups.

Versions before December 2026 kept quotes and notes on words in `quotes.sqlite3`. They become
highlights when the profile opens, and when an older backup is restored. A note on the same words as
a quote goes on that quote's highlight. What the server doesn't have yet is sent at the next sync.
A PDF quote gets its boxes, which the other clients draw, when its page is next shown. The old file
is kept. A synced highlight that was only removed from the desktop's old list of quotes shows again,
because that list never told the server.

EPUB locators retain the chapter and the selected text with its surrounding
context. PDF locators identify a page and the start and end offsets in its
text layer, or its boxes, so a zoom or fit change does not move the highlight onto different
words. Removing a file from the library does not erase its quotes. A changed
edition is a different book rather than an automatic re-anchor to new text.

The [desktop smoke](tools/quotes-smoke.js) checks right-click saving, visible
highlights, navigation, and reopening for both supported text formats. The
[integration tests](core/tests/quotes.rs) cover profiles and backups from
earlier versions, and book identity.
The [Notes smoke](tools/book-notes-smoke.js) covers selection and page notes,
navigation, editing, removal, and restart.

## Notes in a folder

**Notes → Keep in a folder…** writes a Markdown file for each book with notes into a folder you pick,
such as one in an Obsidian vault, and updates it while the app is open as your notes change, here or
on another device. The notes are between `%% cafe:… %%` and `%% cafe:end %%`, which Obsidian hides.
You can write before and after them, and rename the file. A file without those lines is never
changed, and no file is ever deleted: when a book's last note goes, its file stays as it was.
Books on a private shelf are left out, because a file can't be locked; a file written before the book
became private stays.
**Stop** leaves the files as they are.
