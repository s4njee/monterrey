# EPUB editor prototype (B17.7)

One page that opens an EPUB, edits the text of its files with a live preview, lists what is wrong,
undoes across files, and saves a new file. It was made to decide whether Cafe Desktop should have an
editor. Nothing here is part of any build.

```bash
cd spikes/epub-editor && python3 -m http.server 8000     # then open http://localhost:8000
node try.mjs book.epub shot.png                          # needs Playwright
```

## What it showed

Tried on 24 December 2026 in Chromium with six books up to 17 MB, among them Moby-Dick and a
Japanese novel. All opened in about a second or less, took an edit, showed it, refused to save broken markup,
undid and redid, and Calibre read a saved one.

- **Undo is easy.** Keeping every version of the files costs little, because files that didn't change
  are shared. It has to replace the text field's own undo, which knows only one file.
- **Validation is worth having, and small.** The checks here (markup, ids, links, missing and unlisted
  files, title, spine) take about 80 lines. They aren't EPUBCheck, which needs Java and is several times
  the size of the whole desktop app. Its rules on accessibility, media types and EPUB versions are missing.
- **The preview is the costly part.** It has to put styles, pictures and fonts into one sandboxed
  page, and it shows a scrolling chapter, not the reader's pages. A real one should use the reader's own
  rendering, which now reads books only from files on disk.
- **Books are odd.** One names its chapters `.xml`, so the book's list of files must decide what a
  chapter is, not the name.
- **Places and notes are at risk.** They point into a chapter by its text and position. Changing details
  is safe ([file_details.rs](../../desktop/core/src/file_details.rs) keeps them), but editing text can
  move or remove what a highlight points to, and renaming a file loses all of its highlights.

## Recommendation

Don't build a full editor into Cafe now. Calibre and Sigil have good ones, and editing text is where
a mistake costs readers their highlights. If a smaller need turns up, such as fixing a typo or a bad
style sheet, build that alone: one file at a time, never renamed, with these checks, saved the way
`file_details.rs` saves (new file, read back, original kept, same book).
