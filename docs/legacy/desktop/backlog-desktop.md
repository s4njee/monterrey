# Monterrey Desktop appearance, settings, and typography backlog

> **Archived 15 December 2026.** Kept for its history and evidence. Open work moved to the
> single [backlog.md](../../../backlog.md), which cites these story ids. Links were updated for the move; the
> text is otherwise unchanged.

Give readers one place to set up Monterrey and quick controls to adjust the book they're reading. Keep the out-of-box reading experience simple. Put advanced typography behind **Customize**, and keep comics and other fixed-layout pages faithful to the original.

This backlog covers desktop preferences on Linux, macOS, and Windows as those builds are supported. It complements the [production backlog](backlog-prod.md). In particular, the text spacing and local-font stories expand **TYPO-1**, while platform release gates, sync infrastructure, format support, and backup recovery remain in the production plan. Priorities here apply to this settings initiative.

## Starting point

- **App appearance** already follows the system or uses Paper or Paper Night. The small theme control in the shell cycles modes, and the choice is stored in webview local storage. Native interface zoom is a separate setting. [App theme](../../../web/src/theme.ts) · [Desktop window state](../../../desktop/app/src/windows.rs)
- **EPUB reading** already has Auto, Paper, Sepia, Dusk, and Night, plus warmth. Reflowable books can use the publisher's font or a bundled face, change size and line height, choose a width preset, adjust justification and hyphenation, and switch between pages and scrolling. The reader has a quick settings panel. The desktop renderer does not have a blanket publisher-style toggle. [Reading settings](../../../web/src/reader/readingSettings.ts) · [EPUB reader](../../../web/src/reader/EpubReader.tsx)
- **Fixed pages** already have distinct viewing controls. Fixed-layout EPUB offers fit and zoom, and comics have fit, zoom, spreads, and reading direction. Text PDFs offer a separate **Page text** panel. The existing page-view controls should be surfaced consistently, not rebuilt as typography features. [Format coverage](backlog-prod.md#4-reader-and-format-coverage)

## Delivery order

| Milestone | Outcome | Stories |
| --- | --- | --- |
| M1 · P0 | Settings is discoverable. Updates preserve existing choices. Readers can choose app and page appearance independently. | SET-1–3, THM-1–2, TXT-1, TXT-5 |
| M2 · P1 | Readers get practical desktop defaults and finer text control without losing their place. | GEN-1–3, TXT-2–4, TXT-6 |
| M3 · P2 | Readers can bring their own palettes and fonts and reuse a favorite setup. | THM-3, TXT-7–8 |

The verification checklist applies to each milestone. Build the settings scopes and capability model before adding new controls. Wire each control to a real preference and test its round trip before expanding the UI.

## Epic 1 · Settings home and preference scope

### SET-1 · Make Settings easy to find

**Implemented.** The native Settings command, reader link, search and focus return passed the [Linux desktop smoke check](../../../desktop/tools/settings-smoke.js) in wide and narrow windows. macOS and Windows verification is still open.

- Add one desktop Settings surface with **Appearance**, **Reading**, **Library & Startup**, **Accessibility**, and **Storage & Sync**. Open it from the app menu and the platform-appropriate Settings shortcut. Give the reader's Aa panel a direct link to Reading settings.
- Make settings searchable by labels and common terms such as “font size,” “dark mode,” and “resume.” A result opens its panel and sends focus to the control. Keep common reading adjustments in Aa without requiring a trip through Settings.
- Opening Settings twice focuses the existing surface. Keyboard users can open it, reach every control, close it, and return to the control or window they started from.

### SET-2 · Store and migrate choices without resetting them

- Define versioned defaults and distinguish device-only desktop settings from profile reading defaults and book overrides. Migrate existing app theme, reader preferences, and any other existing keys as their controls move. Preserve old font step meanings, previous theme appearance, and existing zoom and per-book view state on first launch after upgrade.
- Reuse the production profile durability and backup work. Test restart, offline launch, malformed and older preferences, and a failed write. A failed save is visible and must not replace the last readable copy. Test concurrent windows changing different fields without one update clobbering the other.
- App appearance, interface scale, paths, cache limits, and font files stay on this device. For additions to synced reading defaults, update the shared settings contract and verify round trips with supported clients before enabling sync. An older client must not silently erase newly added fields.

### SET-3 · Show what’s inherited and what will change

- Label the scope in the UI. App Settings changes device preferences or **Reading defaults**, as appropriate. Aa distinguishes **This book** from **Reading defaults**. Show which values the book overrides.
- Use per-field precedence for supported reading preferences. The shipped default is replaced by a profile default, then by a book override. A device accessibility override, such as forced system contrast, may change rendering without rewriting saved choices. A temporary preview never becomes a saved preference unless applied.
- Reset one field or one scope without touching other scopes, reading position, notes, or highlights. Changing a default updates books that inherit it and leaves explicitly overridden fields alone. Test two books and two windows.

## Epic 2 · Themes for the app and the page

**Implemented.** The Linux [desktop theme smoke](../../../desktop/tools/theme-smoke.js) verifies app and page separation, per-book choices, unchanged artwork and note anchors, and custom palette import, native export, recovery, and restart. The [appearance browser check](../../../web/e2e/desktop-appearance.mjs) covers live system changes, all built-in palettes under light and dark OS settings with increased contrast, custom preview fidelity, two-window updates, and keyboard focus in forced colours. Installed screen-reader and macOS/Windows verification for this pass remain open.

### THM-1 · Ship a small set of distinct app themes

- Replace cycling with an explicit picker and labeled previews. Offer **Follow system**, **Paper**, **Paper Night**, and a cooler **Slate** palette. Preserve existing Paper Night selections on upgrade. Keep the selected explicit palette across OS light and dark changes. Follow system must update an open window when the OS setting changes.
- Extend the existing [theme tokens](../../../design/tokens.json) to cover library, toolbars, sidebar, settings, menus rendered by the app, selection, focus, and disabled states. Native dialogs follow the platform. Every palette must keep controls readable and visibly focused, including in system high-contrast modes.

### THM-2 · Separate page color from the interface

- Keep the existing page palettes and make the Auto behavior explicit as **Follow app**. A reader can pair a dark app with a light page or a light app with a dark page, and save a different page palette for a single book. Preview the page with sample text, a link, and a highlight. Explain when the current format limits preview fidelity.
- Keep EPUB illustrations, comic artwork, and PDF or fixed EPUB pages unfiltered by default. A dark surround or a changed color in the Page text panel must not recolor the original page. Switching palettes or warmth must not move the reader or clear its annotations.

### THM-3 · Let readers build and share palettes

- Add named editable palettes built from a shipped theme. Expose a bounded set of colors with live preview, contrast warnings, revert, and a recovery action if a palette makes the UI hard to use.
- Import and export versioned palette data, with a preview before import. Reject invalid values and do not accept arbitrary CSS, scripts, or external assets. Deleting an active custom palette returns to a built-in theme and leaves book content unchanged.

## Epic 3 · Everyday desktop preferences

### GEN-1 · Customize launch and library defaults

- Offer **Project Gutenberg**, **Open library**, and **Resume last book**. The Gutenberg gallery is already the default when there is no reading session to restore. A failed or missing book falls back to the library without repeatedly trying to reopen it. Respect the existing crash-loop guard. An explicit open-file action takes precedence over a startup preference.
- Surface cover density, default sort, and sort direction in Library settings. Make it clear whether the app remembers the last view or reopens the configured default. Reuse existing library controls where possible, and preserve current choices when upgrading.

### GEN-2 · Make input and accessibility settings predictable

- Surface the existing interface zoom with a plain-language label and a reset. Add a reduced-motion preference that can follow the OS or further limit animations. Verify that focus never disappears during a transition or theme change.
- Make page-turn input configurable where supported. Start with wheel behavior and left/right key behavior for paged reading. Preserve keyboard navigation in sidebars and editable fields, normal scrolling in scroll mode, and per-book comic direction and pan behavior.

### GEN-3 · Give storage and sync a clear home

- Show the library and managed cache locations and their roles. Surface cache usage, the current limit, and eviction or cleanup controls as supported by the production storage work. Cleanup must preview what it removes and never delete original books, annotations, or saved positions.
- Link to existing Backup, Restore, and server controls. Explain what stays local, what syncs, and what backups contain. If settings-only export is added, exclude credentials, server settings, filesystem paths, and font binaries unless a separate existing backup feature explicitly covers them.

## Epic 4 · Text and page presentation

**Implemented, release checks in progress.** The [Linux typography probe](../../../desktop/tools/typography-smoke.js) covers large print, spacing, an imported font, presets, PDF Page text, and the exact EPUB passage through reflow and offline restart. It checks that annotations and saved progress do not change during reflow. The [two-window probe](../../../desktop/tools/typography-scope-smoke.js) checks per-book overrides and device defaults across native windows. A fresh Ubuntu 22.04 install passed [Orca](../../../desktop/tools/orca-smoke-linux.sh) and the [real-server locator check](../../../desktop/tools/server-formats-smoke-linux.sh). The [EPUB fidelity comparison](../../../desktop/EPUB-FIDELITY.md) passed on both Linux WebKitGTK reference builds. The [isolated platform runner](../../../desktop/TYPOGRAPHY-QA.md) passed both phases on Linux. Its Windows and macOS runs, native screen-reader checks on those systems, and the physical iPad round trip under **SRV-4** remain open.

### TXT-1 · Distinguish text size, interface scale, and page zoom

- Show the current EPUB text size and provide labeled adjustment buttons and a reset, with a comfortable large-print range. Preserve current settings on upgrade. Do not apply both system scaling and reader scaling to the same size change.
- Keep text controls separate from app zoom and fixed-page fit or zoom. Verify each affects only its intended surface. If text size gets shortcuts, list them and avoid conflicts with native zoom and reader navigation.

### TXT-2 · Add fine controls for spacing and line length

- Extend **Customize** with paragraph spacing, letter spacing, word spacing, and finer line width and side padding. Keep the shipped presets as quick choices. Give each control a safe range, a named default, preview, and individual reset.
- Test combinations of large text and increased spacing in narrow and wide windows. Ordinary reflowable paragraphs wrap without UI clipping or hidden content. Footnotes, tables, code, and poetry keep their structure and offer usable overflow where needed. This story covers the spacing portion of **TYPO-1**.

### TXT-3 · Choose how strongly reader preferences override the book

- Audit exactly what the desktop Readium integration can override. Provide clear **Publisher typography** and **Reader typography** behavior for supported properties. Do not label a control “Disable all publisher styles” if the renderer only overrides selected properties.
- Allow Start and Justified alignment and language-aware hyphenation where supported. Verify right-to-left alignment, mixed-direction passages, CJK text, ruby, and vertical writing. Preserve headings, emphasis, links, illustrations, and footnote behavior. Use the fidelity fixtures from **EPUB-3** and document renderer limitations in the UI when they affect a control.

### TXT-4 · Keep the reader on the same passage after reflow

- Preserve a text anchor when settings, a window resize, or a one- or two-page change repaginates reflowable EPUB. Prefer the same sentence or paragraph over the same page number. If the anchor cannot resolve, stay in the nearest valid location in the chapter where possible.
- Changing settings, previewing, and canceling must not rewrite highlight anchors or send intermediate preview positions to sync. Verify existing notes, unfinished selections, progress, reopen, and locator compatibility with **SRV-4**.

### TXT-5 · Show controls the format can actually use

| Reading surface | Supported settings to show | Expected limitation |
| --- | --- | --- |
| Reflowable EPUB | Text and page appearance, pages or scroll, and one or two pages where eligible | Explain when the viewport or scroll mode limits the spread |
| Fixed-layout EPUB | Fit, zoom, page layout, and reader surround | Preserve authored composition. No text reflow |
| PDF | Fit, zoom, and reader surround | Typography does not change the canvas. Page text, when available, is a separate surface |
| Comics and image folders | Fit, zoom, spreads, direction, and reader surround | Preserve artwork and do not expose EPUB typography |

- Use the same format capabilities in Settings and Aa. If a general control is unavailable for the current book, say why and keep saved defaults for formats that can use it. Opening a different format must not overwrite any incompatible preference.

### TXT-6 · Make the PDF Page text panel comfortable to read

- Apply supported text preferences such as size, line height, width, and contrast to the **Page text** panel without changing page rendering or search on the PDF. Keep keyboard focus and the current page stable while adjusting, opening, or closing the panel.
- Show a clear unavailable state for scanned or image-only pages without extractable text. OCR remains separate under **OCR-1**.

### TXT-7 · Add local font import and reliable fallback

- Let readers add a supported local font file without installing it system-wide. Validate supported formats and limit input size. Store a managed family identifier, avoid exposing the original path in preferences, and show a readable error for invalid files.
- Keep publisher and bundled options. Use a built-in fallback when the selected file is missing or its glyph coverage is incomplete. Test accented Latin, Arabic, CJK, and emoji without replacement boxes where a fallback glyph is available. Imported fonts are device-only and a missing family never blocks opening a book. This is the local-font portion of **TYPO-1**.

### TXT-8 · Save named reading presets

- Ship editable starting points such as **Large print**, **Compact**, and **Low light**. Preview which reading fields a preset changes before applying it for one book or as the default.
- A preset must not change app chrome, library settings, layout controls for unrelated formats, or saved positions. Editing or deleting a named preset must not unexpectedly alter a book to which it was previously applied.

## Verification for each milestone

- Extend the existing [reading settings unit tests](../../../web/src/reader/readingSettings.test.ts), [reading-defaults E2E](../../../web/e2e/reading-defaults.mjs), and [settings E2E](../../../web/e2e/m5-settings.mjs). Verify upgrade, offline persistence, resets by scope, sync compatibility when applicable, and concurrent-window behavior.
- Use the local [fixture library](../../../desktop/core/tests/fixtures/README.md) and add focused samples as needed for reflowable EPUB, fixed EPUB, text and scanned PDFs, and right-to-left comics. Test typography changes with an open note or highlight and verify that reading position still resolves after restart.
- Run installed-build keyboard and screen-reader checks on each supported target using [A11Y-1](backlog-prod.md#32-r1-shippable-linux-first-release-p0) as the baseline. Cover focus, swatch names and selection, system contrast, interface zoom, text scaling, and the smallest supported window. Extend the [Linux Orca smoke](../../../desktop/tools/orca-smoke-linux.sh) rather than relying only on browser tests.
- Measure settings preview and reflow against the existing [performance baselines](../../../desktop/PERFORMANCE.md). Rapid adjustments must leave the last selected value applied and must not queue a disk write or a sync update for every intermediate slider value.
