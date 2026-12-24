# Release notes

Each release has a file here, named for its version: `1.2.0.md`. The release page starts with it,
and a server offers its text in **Admin → Server** when that version is newer than its own.
Candidates (`1.2.0-rc.1`) use the file of the version they lead to.

`tools/release/version.sh check` refuses to tag a version whose file is missing or doesn't start
with **Breaking changes**, so that anyone updating reads those first:

```markdown
## Breaking changes

- **What stops working,** for whom, and what to do before updating.

## New

- What readers get.

## Fixed

- What no longer goes wrong.
```

Write "None." when nothing breaks. These count as breaking:

- a setting that was removed, renamed or means something else
- `OldestApp` or `OldestDesktop` raised in `server/internal/httpapi/updates.go`
- anything to do by hand before or after updating

A change to the database isn't one: the server makes it by itself, after a backup. Use only headings,
lists and paragraphs, which is what Admin shows.
