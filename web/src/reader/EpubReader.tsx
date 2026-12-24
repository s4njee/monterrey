// The authenticated EPUB reader and the locator harness share one Readium navigator.
import { DecorationStyleType, EpubNavigator, EpubPreferences, TextAlignment, type EpubNavigatorListeners } from '@readium/navigator'
import { HttpFetcher, Locator, LocatorLocations, Manifest, Publication } from '@readium/shared'
import { useCallback, useEffect, useEffectEvent, useLayoutEffect, useMemo, useRef, useState } from 'react'
import { api, bookPath, type Chapter, type ReadingLocator } from '../api'
import { desktop, systemDictionary } from '../platform'
import { readerThemes, type ReaderThemeName } from '../styles/tokens'
import demo from '../spike/SpikeReader.module.css'
import { fittingGutter, loadForMeasuring, proseRatio, zerosFor } from './lineLength'
import { pageAnchor } from './pageAnchor'
import { desktopPublication } from './desktopPublication'
import { webPublication } from './webPublication'
import { rangeAnchor, selectionAnchor } from './selectionAnchor'
import { keyboardPassage, type KeyboardPassage } from './keyboardPassage'
import { BookSearch } from './BookSearch'
import { NotesPanel } from './NotesPanel'
import { HighlightDialog } from './HighlightDialog'
import { lineTints, tints } from './highlightTints'
import { draftOf, newDraft, useHighlights, type HighlightDraft } from './useHighlights'
import type { NoteRecord } from './notes'
import { placeOf, syncsWith } from './quotes'
import { PassageDialog, type PassageAction } from './PassageDialog'
import { FinishNotice, ResumeNotice, finishPrompt, resumePrompt } from './ReaderOptions'
import { ReadingSettingsPanel } from './ReadingSettingsPanel'
import { localFontId, presentationCapabilities, steppedSize, typeMeasure, type DesktopTypography } from './typography'
import { installFontRule, useLocalFont } from './localFonts'
import { serverFontId, serverFontRule, useServerFonts } from './serverFonts'
import { markZoom } from './pageZoom'
import { fontFamily, fontFor, fontScale, fontStack, pagePalette, recordReading, resolve, textSizes, warmthTint, type ReadingSettings } from './readingSettings'
import { publicationNamesFont } from './bookFonts'
import { marginChars, marginGutters } from './readingDefaults'
import { useMedia } from './useMedia'
import { turnVertical } from './verticalText'
import { tapPlace, tapZone } from './tapZones'
import { epubColumns, SPREAD_QUERY, TEXT_SPREAD_QUERY } from './spreads'
import { lookupTerm } from './lookup'
import { useWordLookup } from './useWordLookup'
import { epubSource, type EpubPages } from './epubAloud'
import { useReadAloud } from './useReadAloud'
import { narrationOf, narrationSource } from './narration'
import { pauseMedia, watchBookMedia } from './bookMedia'
import { selectedSentence, watchEpubWords } from './wordLookup'
import { sentenceAround } from './sentence'
import { useQuotes } from './useQuotes'
import { useBookNotes } from './useBookNotes'
import { applyView, defaultView, saveView, savedView, setPages, zoomStep, type FixedFit, type FixedView } from './fixedLayout'
import { ReaderShell } from './ReaderShell'
import { ReadingAidControls } from './ReadingAidControls'
import { AutoScroll } from './AutoScroll'
import { turnPage, useReadingAids } from './readingAids'
import { Ruler } from './ruler'
import { insideBook, watchEpubTaps, type Picture } from './epubTaps'
import { elementNamed, footnoteIn, parseMarkup, splitHref } from './footnotes'
import { ImageViewer } from './ImageViewer'
import { NotePanel } from './NotePanel'
import { patientGo } from './patientGo'
import { useJumpBack } from './jumpBack'
import { PrintPageList, type PageListEntry } from './printedPages'
import { placeMarkers, screenReport, screenSpan } from './screenReport'
import { markPlace, markShown, type ShownPage } from './marks'
import { useMarks } from './useMarks'
import { placeBook } from './readingPlace'
import type { BookReaderView } from './types'
import styles from './reader.module.css'

/** What heard a tap: the book's page, its frame, or a button at the page's side. */
type TapSource = 'page' | 'frame' | 'side'

type Entry = { id: string; path: string; title?: string; error?: string }
type PublicationPosition = { positions: unknown[] }
/** Somewhere to go back to, and its printed page if the book has them. */
type Place = { locator: Locator; printed?: string }
type FrameNote = { text: string; target?: Locator }

// Decorations have no `expand`: with it, Readium draws boxes of its own over the text, which WebKit on
// Linux puts in the wrong place and above the words. Without it, the browser paints the words' background.
const highlightGroup = 'monterrey-highlights'
const noteJumpGroup = 'monterrey-note-jump'
const searchGroup = 'monterrey-search'
const aloudGroup = 'monterrey-aloud'
const noop = () => {}
const pictureFile = /\.(avif|gif|jpe?g|png|svg|webp)$/i
const samePlace = (a: Place, b: Place) => normalizeHref(a.locator.href) === normalizeHref(b.locator.href) &&
  a.locator.locations.position === b.locator.locations.position &&
  Math.abs((a.locator.locations.progression ?? 0) - (b.locator.locations.progression ?? 0)) < 0.0005

function savedNumber(key: string, fallback: number, min: number, max: number) {
  try {
    const value = localStorage.getItem(key)
    const parsed = value === null ? fallback : Number(value)
    if (Number.isInteger(parsed) && parsed >= min && parsed <= max) return parsed
  } catch {
    // Settings work without storage.
  }
  return fallback
}

function saveNumber(key: string, value: number) {
  try { localStorage.setItem(key, String(value)) } catch { /* optional storage */ }
}


// Maps the synced reading settings onto ts-toolkit preferences. With the book's
// own font no family is set, so the publisher's CSS applies. (ts-toolkit has no
// switch for all publisher styles; that option is mobile-only.)
const demoSettings = resolve({})

function preferencesFor(
  palette: { bg: string; ink: string; isDark: boolean }, s: ReadingSettings,
  columns?: number, fontSize?: number, fixed = false, typography?: DesktopTypography, managedFamily?: string, gutter?: number,
) {
  // The surround is themed by ReaderShell. Do not inject palette or text
  // variables into a fixed-layout desktop page.
  if (desktop && fixed) return new EpubPreferences({ scroll: false, ...(columns ? { columnCount: columns } : {}) })
  const publisher = typography?.mode === 'publisher'
  const requested = typography?.font ?? s.font
  const family = managedFamily ?? (localFontId(requested) ? 'Literata' : fontFamily(requested as typeof s.font))
  const measure = typography ? typeMeasure(typography) : marginChars[s.margins]
  const length = zerosFor(measure, publisher ? 'Literata' : family ?? 'Literata')
  return new EpubPreferences({
    backgroundColor: palette.bg,
    textColor: palette.ink,
    // A character the font lacks comes from the next font in the stack, then the
    // device's, rather than showing as a box (B3.1).
    fontFamily: publisher ? null : localFontId(requested)
      ? `"${family}", "Literata", "Noto Sans Arabic", "Noto Sans CJK JP", "Noto Color Emoji", system-ui, sans-serif`
      : family ? fontStack(family) : null,
    fontSize: typography ? typography.size / 16 : fontSize ?? fontScale(s.textSize),
    lineHeight: publisher ? null : typography?.lineHeight ?? s.lineHeight,
    // 0 leaves the book's own spacing (B3.2).
    paragraphSpacing: publisher ? null : typography?.paragraph ?? (s.paragraphSpacing || null),
    letterSpacing: publisher ? null : typography?.letter ?? (s.letterSpacing || null),
    wordSpacing: publisher ? null : typography?.word ?? (s.wordSpacing || null),
    // Margins are a line length (backlog R2.3): ts-toolkit measures characters in
    // the chosen font and narrows the column to fit; the gutter is only the edge,
    // smaller for Minimal and Slim margins.
    pageGutter: typography?.padding ?? gutter ?? 24 * marginGutters[typography?.margins ?? s.margins],
    ...(typography ? { scrollPaddingLeft: typography.padding, scrollPaddingRight: typography.padding } : {}),
    optimalLineLength: length,
    maximalLineLength: length,
    minimalLineLength: Math.min(40, length), // two columns fall back to one below this
    textAlign: publisher ? null : (typography?.justify ?? s.justify) ? TextAlignment.justify : TextAlignment.start,
    hyphens: publisher ? null : typography?.hyphens ?? s.hyphens,
    scroll: !fixed && s.layout === 'scroll', // fixed-layout pages always turn
    ...(columns ? { columnCount: columns } : {}),
    selectionBackgroundColor: palette.isDark ? 'rgba(224,160,74,0.35)' : '#F0D9B8',
  })
}


function normalizeHref(href: string) {
  try { return decodeURI(href).replace(/^\/+/, '') } catch { return href }
}

function atChapter(positions: Locator[], href?: string, number?: number) {
  const numbered = number && number <= positions.length ? positions[number - 1] : undefined
  if (!href) return numbered
  const fragmentAt = href.indexOf('#')
  const base = fragmentAt < 0 ? href : href.slice(0, fragmentAt)
  const matches = (candidate: Locator) => normalizeHref(candidate.href) === normalizeHref(base)
  const target = numbered && matches(numbered) ? numbered : positions.find(matches)
  if (!target || fragmentAt < 0) return target ?? numbered
  const fragment = href.slice(fragmentAt + 1)
  return new Locator({
    href: target.href, type: target.type, title: target.title,
    locations: new LocatorLocations({ fragments: [fragment] }),
  })
}

async function jsonAt(url: string | URL, signal: AbortSignal) {
  const response = await fetch(url, { signal, credentials: 'same-origin' })
  if (!response.ok) {
    if (response.status === 401) window.dispatchEvent(new Event('monterrey:session-expired'))
    // The server says why a book can't be opened, such as DRM (backlog-v1.md L7.2).
    const said = response.status === 422 ? await response.json().catch(() => null) : null
    throw new Error(typeof said?.error === 'string' && !said.error.startsWith('cannot open publication')
      ? said.error : 'The publication could not be loaded.')
  }
  return response.json()
}

export default function EpubReader({ reader }: { reader?: BookReaderView }) {
  const bookId = reader?.book.id
  const apiPath = bookId ? bookPath(bookId) : undefined
  /** Readium gives each frame its file's address as the base. */
  const fileIn = useCallback((doc: Document) => insideBook(doc.baseURI, '',
    new URL(`${apiPath ?? ''}/pub/manifest.json`, location.href).href), [apiPath])
  const progress = reader?.progress
  const saved = reader?.initial
  const startChapter = reader?.start.chapter
  const startPage = reader?.start.page
  const startLocator = reader?.start.locator
  const [id, setId] = useState(() => bookId ?? new URLSearchParams(location.search).get('id') ?? '')
  const [entries, setEntries] = useState<Entry[]>([])
  const [title, setTitle] = useState('')
  const [locator, setLocator] = useState<Locator>()
  const [total, setTotal] = useState(0)
  const [ready, setReady] = useState(false)
  const [revision, setRevision] = useState(0)
  const [demoTheme, setDemoTheme] = useState<ReaderThemeName>('paper')
  const [demoSize, setDemoSize] = useState(1)
  const [debugJump, setDebugJump] = useState('')
  const [pageChoice, setPageChoice] = useState(() => savedNumber('monterrey.epub.columns', 0, 0, 2))
  // Fixed-layout books (backlog F1.2): fit and zoom, remembered per book.
  const fixed = reader?.book.layout === 'fixed'
  const [view, setView] = useState<FixedView>(() => fixed && bookId ? savedView(bookId) : defaultView)
  const viewRef = useRef(view)
  // Whether the pages are bigger than the reader, which then scrolls rather than turning pages.
  const [fixedScrolls, setFixedScrolls] = useState(false)
  const [error, setError] = useState('')
  const [annotationError, setAnnotationError] = useState('')
  const [selection, setSelection] = useState<Locator>()
  const [passages, setPassages] = useState<KeyboardPassage[]>()
  // Search from the selection menu: the words, and a count that opens the panel.
  const [searchFor, setSearchFor] = useState({ text: '', request: 0 })
  const [language, setLanguage] = useState<string>()
  // What the page shows: the printed page and, for marks, how much of the file. Read after it has
  // painted, and again once a reflow has settled.
  const [shown, setShown] = useState<{ printed?: string; page?: ShownPage }>({})
  const [settled, setSettled] = useState(0)
  /** The recording that came with the book: the SMIL file of each chapter that has one (B15.6). */
  const narration = useRef(new Map<string, string>())
  const pageList = useRef<PrintPageList | undefined>(undefined)
  const pageListEntries = useRef<PageListEntry[]>([])
  const [printedLabels, setPrintedLabels] = useState<readonly string[]>([])
  const back = useJumpBack<Place>(samePlace)
  const jumping = useRef(0)
  const [note, setNote] = useState<FrameNote>()
  const [picture, setPicture] = useState<Picture>()
  const highlights = useHighlights(bookId)
  const quotes = useQuotes(highlights)
  const marks = useMarks(bookId)
  const bookNotes = useBookNotes(bookId, marks, highlights)
  const wordLookup = useWordLookup(language, bookId)
  const onWordMenu = useEffectEvent((event: MouseEvent, root: Element) => wordLookup.context(event, root, (range) => {
    const frame = root.ownerDocument.defaultView?.frameElement as HTMLIFrameElement | null
    const href = frame?.dataset.originalHref
    const here = nav.current?.currentLocator
    const anchor = href && (!here || normalizeHref(here.href) !== normalizeHref(href))
      ? allPositions.current.find((position) => normalizeHref(position.href) === normalizeHref(href)) : here
    if (!anchor) return
    const target = rangeAnchor(anchor, range, true)
    if (!target?.text?.highlight?.trim()) return
    return { quote: () => { void saveQuote(target) }, note: () => beginTextNote(target) }
  }))
  const onWordDouble = useEffectEvent((event: MouseEvent, root: Element) => wordLookup.double(event, root))
  const onHighlight = useEffectEvent((item: NoteRecord) => openNote(item))
  const dismissWordMenu = wordLookup.dismiss
  const arrived = useEffectEvent((l: Locator) => { if (!jumping.current) back.arrived({ locator: l }) })
  /** A link in the text: a note opens over the page, anything else in the book is a jump. */
  const onLink = useEffectEvent(async (href: string, doc: Document, signal: AbortSignal) => {
    const file = fileIn(doc)
    if (!apiPath || file === undefined) return
    const root = new URL(`${apiPath}/pub/manifest.json`, location.href).href
    const inside = insideBook(href, file, root)
    if (inside === undefined) return
    const [path, fragment] = splitHref(inside)
    if (pictureFile.test(path)) {
      setPicture({ src: new URL(inside, root).href, caption: '' })
      return
    }
    const target = atChapter(allPositions.current, fragment ? `${path}#${fragment}` : path)
    let text: string | undefined
    if (fragment) {
      const sameFile = splitHref(file)[0] === path
      const other = sameFile ? doc : await fetch(new URL(inside, root), { signal, credentials: 'same-origin' })
        .then(async (response) => response.ok ? parseMarkup(await response.text()) : undefined).catch(() => undefined)
      if (signal.aborted) return
      text = other && footnoteIn(other, inside, doc)
    }
    if (text) setNote({ text, target })
    else if (target) void jumpTo(target)
  })
  const [draft, setDraft] = useState<HighlightDraft>()
  const [finish, setFinish] = useState(false)
  const selections = useRef<NoteRecord[]>([])
  const container = useRef<HTMLDivElement>(null)
  const nav = useRef<EpubNavigator | null>(null)
  const allPositions = useRef<Locator[]>([])
  const appliedPreferences = useRef('')
  const pendingPreferences = useRef(Promise.resolve())
  const preferencesRevision = useRef(0)
  // The place to return to after a reflow (backlog R3.3): the first words on the
  // page when the reader last turned to it. Positions reported while the layout
  // changes, or while returning to it, don't move it, so a run of setting
  // changes keeps the same passage in view.
  const stableLocator = useRef<Locator | undefined>(undefined)
  const resizing = useRef(false)
  const jumpingToText = useRef(false)
  const navigationRevision = useRef(0)
  const release = useRef<number | undefined>(undefined)
  /** Returns to the anchor, then tracks the reader's position again. */
  const returnToPlace = useCallback((navigator: EpubNavigator | null) => {
    if (!resizing.current || jumpingToText.current) return
    const anchor = stableLocator.current
    const revision = preferencesRevision.current
    const done = () => {
      if (revision !== preferencesRevision.current) return
      window.clearTimeout(release.current)
      release.current = window.setTimeout(() => {
        resizing.current = false
        setSettled((n) => n + 1)
      }, 300)
    }
    if (anchor && navigator && nav.current === navigator) {
      navigator.go(anchor, false, (found) => {
        if (revision !== preferencesRevision.current || !resizing.current) return
        if (!found && anchor.text) navigator.go(new Locator({
          href: anchor.href, type: anchor.type, locations: anchor.locations,
        }), false, done)
        else done()
      })
    }
    else done()
  }, [])
  const userNavigation = useCallback(() => {
    navigationRevision.current++
    jumpingToText.current = false
    resizing.current = false
    window.clearTimeout(release.current)
  }, [])
  const rtl = reader?.book.readingDirection === 'rtl'
  const landscape = useMedia(fixed ? SPREAD_QUERY : TEXT_SPREAD_QUERY)
  const columns = epubColumns(pageChoice, landscape, !fixed && reader?.reading.layout === 'scroll')
  const chosen = reader?.reading ?? demoSettings
  // Whether the book names a font of its own: until it's known, Book's own applies.
  const [bookFont, setBookFont] = useState<boolean>()
  // An uploaded font (B3.9) that has since been removed reads in Literata.
  const serverFonts = useServerFonts()
  const serverId = serverFontId(chosen.font)
  const serverFont = serverFonts?.find((f) => f.id === serverId)
  const settings = useMemo(() => {
    let font = fontFor(chosen.font, bookFont)
    if (serverId && serverFonts && !serverFont) font = 'literata'
    return font === chosen.font ? chosen : { ...chosen, font }
  }, [chosen, bookFont, serverId, serverFonts, serverFont])
  const palette = reader ? pagePalette(settings.pageTheme, reader.appDark, desktop ? settings.warmth : 0, settings.pageColors) : readerThemes[demoTheme]
  const fontSize = reader ? undefined : demoSize
  const chosenType = reader?.typography?.type
  const typography = useMemo(() => chosenType?.font === 'publisher' && bookFont === false
    ? { ...chosenType, font: 'literata' } : chosenType, [chosenType, bookFont])
  const localFont = useLocalFont(fixed || typography?.mode !== 'reader' ? undefined : typography.font)
  const fontRule = localFont?.rule ?? (serverFont && !fixed ? serverFontRule(serverFont) : undefined)
  const fontReady = useEffectEvent((doc: Document) => installFontRule(doc, fontRule))
  useEffect(() => {
    for (const iframe of container.current?.querySelectorAll('iframe') ?? []) {
      if (iframe.contentDocument) installFontRule(iframe.contentDocument, fontRule)
    }
  }, [fontRule])

  // Line lengths are measured in the reading font; re-apply once it has loaded.
  const family = localFont?.family ?? fontFamily((typography?.font ?? settings.font) as typeof settings.font) ?? 'Literata'
  const [measured, setMeasured] = useState(() => proseRatio(family) !== undefined)
  useEffect(() => {
    if (proseRatio(family) !== undefined) return
    let live = true
    void loadForMeasuring(family).then(() => { if (live) setMeasured((m) => !m) })
    return () => { live = false }
  }, [family])
  // A single page of text gives its margins to the line where there isn't room for both (B3.10).
  const [width, setWidth] = useState(0)
  useLayoutEffect(() => { setWidth(container.current?.clientWidth ?? 0) }, [])
  const gutter = desktop || fixed || columns === 2 ? undefined
    : fittingGutter(width, fontSize ?? fontScale(settings.textSize), marginChars[settings.margins], marginChars.normal, family,
      24 * marginGutters[settings.margins])
  const preferencesKey = JSON.stringify(desktop && fixed ? [columns] : [
    palette.bg, palette.ink, settings.font, settings.textSize, settings.margins, settings.layout,
    settings.lineHeight, settings.justify, settings.hyphens, settings.paragraphSpacing, settings.letterSpacing, settings.wordSpacing, fontSize, bookId ? columns : null, measured, typography, localFont?.family, gutter,
  ])
  const columnsNow = useEffectEvent(() => columns)
  const toggleControls = useRef<(() => void) | null>(null)
  // Safari gives a tap beside a button to that button as well. Between the book's frame and the
  // buttons at the page's sides, that would turn two pages for one tap.
  const lastTap = useRef<{ from: TapSource; at: number }>(undefined)
  function newTap(from: TapSource) {
    const last = lastTap.current, at = performance.now()
    if (last && last.from !== from && at - last.at < 400) return false
    lastTap.current = { from, at }
    return true
  }
  /** A finger's tap `x` pixels across a page `width` wide, on the book or beside it (B2.8). */
  function tapAt(x: number, width: number, from: TapSource = 'page') {
    if (!newTap(from)) return
    // Taps don't turn text that scrolls, or a fixed page that's larger than the screen.
    const turns = fixed ? !fixedScrolls : settings.layout !== 'scroll'
    const zone = turns ? tapZone(x, width, rtl) : 'controls'
    if (zone === 'controls') toggleControls.current?.()
    else turn(zone === 'forward' ? 1 : -1)
  }
  const tapped = useEffectEvent(tapAt)
  const touched = useRef<{ x: number; y: number }>(undefined)
  const initialPreferences = useEffectEvent(() => {
    appliedPreferences.current = preferencesKey
    return preferencesFor(palette, settings, bookId ? columns : undefined, fontSize, fixed, typography, localFont?.family, gutter)
  })
  /**
   * Sizes a fixed-layout book's pages for the reader's fit and zoom, and after a page turn
   * scrolls back to the top of the new page.
   */
  const showView = useCallback((navigator: EpubNavigator | null = nav.current, turned = false) => {
    const element = container.current
    if (!fixed || !navigator || !element || nav.current !== navigator) return
    setFixedScrolls(applyView(navigator, viewRef.current, element))
    if (turned) element.scrollTop = 0
  }, [fixed])
  const changeView = useCallback((next: FixedView) => {
    viewRef.current = next
    setView(next)
    if (bookId) saveView(bookId, next)
    showView()
  }, [bookId, showView])
  // Words per Readium position, for reading-speed samples on page turns. Fixed-layout pages
  // are looked at more than read, so they give none.
  const wordsPerPosition = reader && !fixed && reader.book.pageCount > 0
    ? (reader.book.wordCount ?? 0) / reader.book.pageCount : 0
  const sampleWords = useRef(wordsPerPosition)
  useEffect(() => { sampleWords.current = wordsPerPosition }, [wordsPerPosition])

  // One text size up or down, said in a small label for a moment (B3.7).
  const [sizeSaid, setSizeSaid] = useState<string>()
  const sizeTimer = useRef<number | undefined>(undefined)
  useEffect(() => () => window.clearTimeout(sizeTimer.current), [])
  function stepSize(step: -1 | 0 | 1) {
    if (!reader) return
    let said: string
    if (reader.typography) {
      const size = step ? steppedSize(reader.typography.type.size, step) : undefined
      reader.typography.change({ size: size ?? null })
      said = size ? `${size} px` : 'as in your settings'
    } else {
      const size = step ? Math.max(0, Math.min(textSizes - 1, settings.textSize + step)) : undefined
      reader.setReading({ textSize: size })
      said = size === undefined ? (reader.bookOnly?.on ? 'as in your settings' : 'as in your browser') : `${size + 1} of ${textSizes}`
    }
    setSizeSaid(`Text size ${said}`)
    window.clearTimeout(sizeTimer.current)
    sizeTimer.current = window.setTimeout(() => setSizeSaid(undefined), 1600)
  }

  function clearSelection() {
    for (const frame of container.current?.querySelectorAll('iframe') ?? []) {
      frame.contentDocument?.getSelection()?.removeAllRanges()
    }
    setSelection(undefined)
  }

  function openNote(item: NoteRecord) {
    highlights.setError('')
    setDraft(draftOf(item))
  }

  function selectPassage() {
    const current = nav.current?.currentLocator
    if (!current) return
    const frames = Array.from(container.current?.querySelectorAll<HTMLIFrameElement>('iframe:not([aria-hidden=true])') ?? [])
    setPassages(frames.flatMap((frame, i) => {
      const doc = frame.contentDocument
      const href = frame.dataset.originalHref
      const anchor = href ? allPositions.current.find((position) => position.href === href) ?? current : current
      const excerpt = doc && keyboardPassage(doc, anchor, `Page ${anchor.locations.position ?? i + 1}`)
      return excerpt ? [excerpt] : []
    }))
  }

  function applyPassage(action: PassageAction, target: Locator) {
    setPassages(undefined)
    const quote = target.text?.highlight ?? ''
    if (action === 'highlight') {
      if (desktop) void saveQuote(target)
      else void saveHighlight(newNote(target))
    }
    else if (action === 'note') {
      if (desktop) beginTextNote(target)
      else { highlights.setError(''); setDraft(newNote(target)) }
    }
    else if (action === 'search') {
      setSearchFor((current) => ({ text: quote.replace(/\s+/g, ' ').trim().slice(0, 100), request: current.request + 1 }))
    } else if (action === 'translate') wordLookup.translate(quote)
    else wordLookup.lookup(quote, sentenceAround(target.text?.before ?? '', quote, target.text?.after ?? ''))
  }

  /** A selection's place, with the page being shown, which the navigator leaves out. */
  function placed(target: Locator) {
    const value = target.serialize() as ReadingLocator, here = stableLocator.current ?? locator
    if (value.locations?.position !== undefined || !here || normalizeHref(here.href) !== normalizeHref(target.href)) return value
    const { position, progression, totalProgression } = here.locations
    return { ...value, locations: { position, progression, totalProgression, ...value.locations } }
  }
  const newNote = (target: Locator) => newDraft(placed(target), target.text?.highlight ?? '')

  async function saveQuote(target: Locator) {
    if (await quotes.add(placed(target))) clearSelection()
  }

  function beginTextNote(target: Locator) {
    const text = target.text?.highlight?.trim() ? target.text.highlight : undefined
    if (!text) return
    bookNotes.begin({ kind: 'text', text, locator: placed(target) }, true)
    clearSelection()
  }

  async function saveHighlight(note: HighlightDraft, deleted = false) {
    if (!await highlights.save(note, deleted)) return
    clearSelection()
    setDraft(undefined)
  }

  useEffect(() => {
    if (bookId) return
    const controller = new AbortController()
    jsonAt('/spike/pubs/', controller.signal).then(setEntries)
      .catch((e) => { if (!controller.signal.aborted) setError((e as Error).message) })
    return () => controller.abort()
  }, [bookId])

  useEffect(() => {
    if (!id || !container.current) return
    const controller = new AbortController()
    const signal = controller.signal
    let navigator: EpubNavigator | undefined
    let webAssets: ReturnType<typeof webPublication> | undefined
    let previousPosition: number | undefined
    let turnedAt = 0
    let finishOffered = false
    let active = false
    // StrictMode creates a distinct host for each navigator while a previous one is closing.
    const host = document.createElement('div')
    host.className = apiPath ? styles.epubHost : demo.host
    container.current.appendChild(host)
    const stopWordLookup = desktop && apiPath ? watchEpubWords(host,
      (event, root) => onWordMenu(event, root), (event, root) => onWordDouble(event, root), dismissWordMenu) : undefined
    const stopTaps = apiPath && !fixed ? watchEpubTaps(host, {
      link: (href, doc) => { void onLink(href, doc, signal) },
      picture: (picture) => setPicture(picture),
    }) : undefined
    const book = new URL(`${apiPath}/pub/`, location.href).href
    const stopMedia = apiPath ? watchBookMedia(host, (url) => url.startsWith(book)) : undefined
    let pendingAnchor = 0
    const remember = (l: Locator) => {
      if (fixed) {
        stableLocator.current = l
        if (active) progress?.observe(l.serialize() as ReadingLocator)
        return
      }
      if (resizing.current) return
      window.cancelAnimationFrame(pendingAnchor)
      stableLocator.current = l
      // Save a textual anchor after the new page has painted. Pagination is
      // different on an iPad, so chapter progression alone cannot resume it.
      pendingAnchor = window.requestAnimationFrame(() => {
        if (signal.aborted || resizing.current || stableLocator.current !== l) return
        const anchor = l.text?.highlight ? l : pageAnchor(l, host) ?? l
        stableLocator.current = anchor
        if (active) progress?.observe(anchor.serialize() as ReadingLocator)
      })
    }

    ;(async () => {
      const path = apiPath ? `${apiPath}/pub/manifest.json` : `/spike/pubs/${encodeURIComponent(id)}/manifest.json`
      const manifestUrl = new URL(path, location.href).href
      const [rawManifest, rawPositions] = await Promise.all([
        jsonAt(manifestUrl, signal), jsonAt(new URL('~readium/positions.json', manifestUrl), signal),
      ]) as [unknown, PublicationPosition]
      if (signal.aborted) return
      const manifest = Manifest.deserialize(rawManifest)
      if (!manifest) throw new Error('The EPUB manifest could not be opened.')
      manifest.setSelfLink(manifestUrl)
      const isolated = desktop && apiPath ? desktopPublication(manifestUrl) : undefined
      const fonts = isolated?.fonts ?? `${location.origin}/fonts/`
      webAssets = !desktop && apiPath ? webPublication(manifestUrl, signal) : undefined
      const publication = new Publication({ manifest, fetcher: (isolated ?? webAssets)?.fetcher ?? new HttpFetcher(undefined, manifestUrl) })
      narration.current = narrationOf(manifest.readingOrder)
      setBookFont(undefined)
      void publicationNamesFont(publication).then((names) => { if (!signal.aborted) setBookFont(names) }, () => {})
      const positions = rawPositions.positions.map(Locator.deserialize).filter((p): p is Locator => !!p)
      allPositions.current = positions
      pageListEntries.current = ((rawManifest as { pageList?: PageListEntry[] }).pageList ?? []).filter((entry) => entry?.href)
      pageList.current = new PrintPageList(pageListEntries.current, manifest.readingOrder.items.map((link) => link.href))
      setPrintedLabels(pageList.current.isEmpty ? [] : pageList.current.labels)
      const manual = new URLSearchParams(location.search).get('loc')
      const resource = startLocator && positions.find((p) => normalizeHref(p.href) === normalizeHref(startLocator.href))
      const searchTarget = resource && Locator.deserialize({ ...startLocator, href: resource.href, type: resource.type })
      let initial = apiPath
        ? searchTarget || atChapter(positions, startChapter, startPage) || Locator.deserialize(saved)
        : manual ? Locator.deserialize(JSON.parse(manual)) : undefined

      // The SDK accepts the initial Locator as-is. Use the reading-order href for
      // locally stored positions written with a leading slash by another renderer.
      if (initial && !positions.some((p) => p.href === initial?.href)) {
        const canonical = positions.find((p) => normalizeHref(p.href) === normalizeHref(initial?.href ?? ''))
        if (canonical) initial = new Locator({
          href: canonical.href, type: initial.type, locations: initial.locations, text: initial.text,
        })
      }

      const listeners: EpubNavigatorListeners = {
        frameLoaded: (view) => {
          const frame = view.frameElement
          if (frame) frame.setAttribute('title', view.document.title || 'Book text')
          if (!fixed) {
            markZoom(view.document)
            // A pinch changes the text size instead of the browser's zoom (B3.7).
            view.document.documentElement.style.touchAction = 'pan-x pan-y'
          } else view.document.documentElement.style.touchAction = 'manipulation' // no zoom on two quick taps
          const file = fileIn(view.document)
          if (!fixed && file) placeMarkers(view.document, (pageList.current?.idsIn(file) ?? [])
            .map((id) => elementNamed(view.document, id)).filter((element) => element !== undefined))
          if (desktop && !fixed) {
            fontReady(view.document)
            // Keep long prose and table cell content usable at large text
            // sizes without flattening authored tables, code, ruby or notes.
            if (!view.document.head.querySelector('[data-monterrey-overflow]')) {
              const style = view.document.createElementNS('http://www.w3.org/1999/xhtml', 'style')
              style.setAttribute('data-monterrey-overflow', '')
              // Tables and code scroll sideways instead (reader-pages.css, B3.3).
              style.textContent = ':where(p, li, blockquote, dd){overflow-wrap:anywhere}'
              view.document.head.append(style)
            }
          }
        },
        positionChanged: (l) => {
          if (signal.aborted || (!fixed && resizing.current)) return
          setLocator(l)
          remember(l)
          arrived(l)
          const page = l.locations.position
          // A forward turn of 1–3 pages is reading time; jumps and back turns aren't.
          if (active && page && previousPosition && page > previousPosition && page - previousPosition <= 3 && turnedAt) {
            recordReading((page - previousPosition) * sampleWords.current, (Date.now() - turnedAt) / 1000)
          }
          if (page !== previousPosition) turnedAt = Date.now()
          // Pages can differ in size; a new one starts at its top.
          if (page !== previousPosition && !signal.aborted) showView(navigator ?? null, true)
          if (active && page && previousPosition && !finishOffered && page !== previousPosition &&
            positions.length > 1 && page >= positions.length) {
            setFinish(true)
            finishOffered = true
          }
          previousPosition = page
        },
        viewportChanged: noop, timelineItemChanged: noop,
        tap: (e) => {
          const page = host.closest('[data-reader-surface]') ?? host
          const x = tapPlace(e, page)
          if (x !== undefined) tapped(x, page.clientWidth)
          return true // or Readium would turn the page by its own zones
        },
        click: () => false, zoom: noop, miscPointer: noop, scroll: noop,
        customEvent: noop, handleLocator: () => Boolean(isolated),
        textSelected: (selected) => {
          if (apiPath && !signal.aborted && !resizing.current) {
            setSelection(selected.locator && selected.text ? selectionAnchor(selected.locator, selected.text, host, desktop) : undefined)
          }
        },
        contentProtection: noop, contextMenu: noop, peripheral: noop,
      }

      navigator = new EpubNavigator(host, publication, listeners, positions, initial, {
        preferences: initialPreferences(), defaults: {},
        // A publication served over HTTP (including the Windows desktop
        // origin) must be able to load its own stylesheet and artwork there.
        // The toolkit still upgrades insecure resources for HTTPS books.
        upgradeInsecureRequests: 'auto',
        injectables: {
          rules: [
            {
              resources: [/\.x?html$/i, /.*/],
              append: [
                { as: 'link', rel: 'stylesheet', url: `${fonts}reader-fonts.css`, condition: (isolated ?? webAssets)?.protectFrame },
                // Whole tables, code, headings kept with their text, figures
                // (B3.3). A fixed-layout page is shown as made.
                ...(fixed ? [] : [{ as: 'link' as const, rel: 'stylesheet', url: `${fonts}reader-pages.css` }]),
              ],
            },
          ],
          allowedDomains: [isolated ? fonts : location.origin],
        },
      })
      nav.current = navigator
      await navigator.load()
      if (signal.aborted) return
      if (fixed) {
        const anchor = navigator.currentLocator
        setPages(navigator, columnsNow())
        showView(navigator)
        // The pool initially uses auto spreads, even if preferences say one
        // page. Its displayed slide can then differ from the saved locator.
        if (anchor && !navigator.viewport.readingOrder.includes(anchor.href)) {
          await new Promise<boolean>((resolve) => navigator?.go(anchor, false, resolve))
        }
        if (signal.aborted) return
        showView(navigator)
      }
      active = Boolean(apiPath)
      if (apiPath) {
        navigator.registerDecorationObserver(highlightGroup, {
          onDecorationActivated: (event) => {
            const item = selections.current.find((record) => record.id === event.decoration.id)
            if (item) onHighlight(item)
            return !!item
          },
        })
        const current = navigator.currentLocator
        if (current) {
          // Initialize synchronously so an immediate page turn cannot replace
          // this first observation before BrowserProgress sees it.
          const anchor = initial?.text?.highlight ? initial : fixed ? current : pageAnchor(current, host) ?? current
          stableLocator.current = anchor
          progress?.observe(anchor.serialize() as ReadingLocator)
        }
        progress?.opened()
      } else {
        ;(window as unknown as { __nav?: EpubNavigator }).__nav = navigator
      }
      setTitle(manifest.metadata.title.getTranslation() ?? '')
      setLanguage(manifest.metadata.languages?.[0])
      setTotal(positions.length)
      setReady(true)
    })().catch((e) => { if (!signal.aborted) setError((e as Error).message) })

    return () => {
      controller.abort()
      stopWordLookup?.()
      stopTaps?.()
      stopMedia?.()
      window.cancelAnimationFrame(pendingAnchor)
      window.clearTimeout(release.current)
      jumpingToText.current = false
      resizing.current = false
      if (nav.current === navigator) nav.current = null
      webAssets?.fetcher.close()
      void navigator?.destroy().catch(() => {})
      host.remove()
    }
  }, [id, apiPath, progress, saved, startChapter, startPage, startLocator, revision, rtl, showView, fixed, userNavigation, dismissWordMenu, fileIn])

  // Width changes (the settings sidebar, rotation, window resizes) reflow the
  // book; once the size settles, go back to where the reader was.
  useEffect(() => {
    const element = container.current
    if (!element || !ready) return
    let width = element.clientWidth
    let timer: number | undefined
    const observer = new ResizeObserver(() => {
      if (fixed) {
        window.clearTimeout(timer)
        timer = window.setTimeout(() => showView(nav.current), 250)
        return
      }
      if (element.clientWidth === width) return
      width = element.clientWidth
      setWidth(width)
      resizing.current = true
      window.clearTimeout(timer)
      timer = window.setTimeout(() => returnToPlace(nav.current), 250)
    })
    observer.observe(element)
    return () => {
      observer.disconnect()
      window.clearTimeout(timer)
    }
  }, [ready, returnToPlace, fixed, showView])

  useEffect(() => {
    if (!ready || appliedPreferences.current === preferencesKey) return
    appliedPreferences.current = preferencesKey
    // Keep the reader's place through the reflow (backlog R3.3).
    const navigator = nav.current
    if (!navigator) return
    const current = navigator.currentLocator
    if (!resizing.current && current && !stableLocator.current?.text?.highlight) {
      stableLocator.current = pageAnchor(current, container.current) ?? current
    }
    const revision = ++preferencesRevision.current
    window.clearTimeout(release.current)
    if (!fixed) resizing.current = true
    const next = preferencesFor(palette, settings, bookId ? columns : undefined, fontSize, fixed, typography, localFont?.family, gutter)
    pendingPreferences.current = pendingPreferences.current.catch(() => {}).then(async () => {
      if (revision !== preferencesRevision.current || nav.current !== navigator) return
      try {
        await navigator.submitPreferences(next)
        if (!fixed) {
          for (const iframe of container.current?.querySelectorAll('iframe') ?? []) {
            if (iframe.contentDocument?.body) markZoom(iframe.contentDocument)
          }
        }
        if (revision === preferencesRevision.current && nav.current === navigator) {
          if (fixed) showView(navigator)
          else returnToPlace(navigator)
        }
      } catch {
        if (revision === preferencesRevision.current) resizing.current = false
      }
    })
  }, [ready, palette, settings, fontSize, typography, localFont, columns, bookId, gutter, preferencesKey, returnToPlace, fixed, showView])

  useEffect(() => {
    selections.current = highlights.live
    if (!apiPath || !ready) return
    nav.current?.applyDecorations(highlights.live.flatMap((record) => {
      const location = Locator.deserialize(record.value.locator)
      if (!location) return []
      const underline = record.value.style === 'underline', colors = underline ? lineTints : tints
      return [{
        id: record.id, locator: location,
        style: {
          type: underline ? DecorationStyleType.Underline : DecorationStyleType.Highlight, enforceContrast: false,
          tint: (colors[record.value.color ?? 'paper'] ?? colors.paper)[palette.isDark ? 1 : 0],
        },
      }]
    }), highlightGroup)
  }, [apiPath, highlights.live, palette.isDark, ready])

  useEffect(() => {
    if (bookId) return
    const key = (e: KeyboardEvent) => {
      if ((e.target as Element | null)?.closest?.('textarea, select, input')) return
      if (e.key === 'ArrowRight') nav.current?.goForward(false, noop)
      if (e.key === 'ArrowLeft') nav.current?.goBackward(false, noop)
    }
    window.addEventListener('keydown', key)
    return () => window.removeEventListener('keydown', key)
  }, [bookId])

  function turn(step: number) {
    clearSelection()
    userNavigation()
    const flip = () => {
      const shown = fixed ? undefined : shownDocument()?.defaultView
      if (shown && turnVertical(shown, step > 0)) return
      if (step > 0) nav.current?.goForward(false, noop)
      else nav.current?.goBackward(false, noop)
    }
    if (settings.layout === 'scroll' && !fixed) flip()
    else turnPage(container.current, step > 0 !== rtl ? 1 : -1, flip) // (B3.12)
  }

  // The reading ruler (B3.11), one in each frame: text that reflows has lines to follow.
  const aids = useReadingAids()
  const rulers = useRef(new Map<Document, Ruler>())
  const rulerLines = !reader || fixed ? 0 : aids.ruler
  const rulerOn = rulerLines > 0, paper = palette.bg, scrolls = !fixed && settings.layout === 'scroll'
  useEffect(() => {
    const element = container.current, made = rulers.current
    if (!element || !ready || !rulerLines) return
    const sync = () => {
      const docs = Array.from(element.querySelectorAll('iframe'), (frame) => frame.contentDocument)
      for (const [doc, ruler] of made) if (!docs.includes(doc)) { ruler.close(); made.delete(doc) }
      for (const doc of docs) {
        const look = { lines: rulerLines, paper, scroll: scrolls, rtl }
        if (!doc?.body || !doc.defaultView) continue
        const ruler = made.get(doc)
        if (ruler) ruler.change(look)
        else made.set(doc, new Ruler(doc.defaultView, look))
      }
    }
    const observer = new MutationObserver(sync)
    observer.observe(element, { childList: true, subtree: true })
    element.addEventListener('load', sync, true)
    sync()
    return () => {
      observer.disconnect()
      element.removeEventListener('load', sync, true)
    }
  }, [ready, rulerLines, paper, scrolls, rtl])
  useEffect(() => {
    const made = rulers.current
    if (rulerOn) return () => {
      for (const ruler of made.values()) ruler.close()
      made.clear()
    }
  }, [rulerOn])

  /** The frame being read. */
  function shownDocument() {
    return Array.from(container.current?.querySelectorAll<HTMLIFrameElement>('iframe') ?? [])
      .find((frame) => frame.style.visibility !== 'hidden' && frame.getAttribute('aria-hidden') !== 'true')?.contentDocument
  }
  function moveRuler(forward: boolean) {
    const doc = shownDocument()
    return (doc && rulers.current.get(doc)?.step(forward)) ?? false
  }

  /** Keep an explicitly chosen quote, not an earlier line that shares its page. */
  function goTo(destination: Locator, record = true) {
    const navigator = nav.current
    if (!navigator) return Promise.resolve(false)
    userNavigation()
    const revision = navigationRevision.current
    const exact = !fixed && !!destination.text?.highlight
    if (exact) {
      jumpingToText.current = true
      resizing.current = true
    }
    const wanted = () => nav.current === navigator && revision === navigationRevision.current
    return new Promise<boolean>((resolve) => patientGo(navigator, destination, wanted, (ok) => {
      if (!wanted()) {
        resolve(false)
        return
      }
      if (fixed && ok) {
        // Readium reports fixed pages turned to, but not ones it is sent to.
        const at = navigator.currentLocator
        stableLocator.current = at
        setLocator(at)
        if (record) progress?.observe(at.serialize() as ReadingLocator)
      }
      if (exact) {
        jumpingToText.current = false
        if (ok) {
          stableLocator.current = destination
          setLocator(destination)
          if (record) progress?.observe(destination.serialize() as ReadingLocator)
        }
        // The SDK attaches its page listeners after invoking this callback.
        // Ignore the first viewport update so it cannot replace the quote.
        release.current = window.setTimeout(() => {
          resizing.current = false
          setSettled((n) => n + 1)
        }, 300)
      }
      resolve(ok)
    }))
  }

  /** Goes somewhere else in the book, keeping the way back to here (B4.1). */
  async function jumpTo(destination: Locator, keep = true) {
    const navigator = nav.current
    if (!navigator) return false
    const from = here()
    if (keep && from) back.left(from)
    jumping.current++
    const ok = await goTo(destination)
    // Positions reported while the page settles are not where the reader turned to.
    window.setTimeout(() => {
      jumping.current--
      const now = nav.current === navigator ? navigator.currentLocator : undefined
      if (now && !jumping.current) back.arrived({ locator: now })
    }, 400)
    return ok
  }

  function goBack() {
    const place = back.target
    if (!place) return
    back.taken()
    void jumpTo(place.locator, false)
  }

  function jumpChapter(chapter: Chapter) {
    const target = atChapter(allPositions.current, chapter.href, chapter.startPosition)
    if (target) void jumpTo(target)
  }

  /** The place a printed page starts. */
  function printedPlace(index: number) {
    const [file, id] = splitHref(pageListEntries.current[index]?.href ?? '')
    return atChapter(allPositions.current, id ? `${file}#${id}` : file)
  }

  const shownHref = locator?.href
  useEffect(() => {
    if (!ready || !shownHref) return
    const frame = window.requestAnimationFrame(() => {
      const pages = pageList.current
      if (fixed) {
        const files = nav.current?.viewport.readingOrder.map(normalizeHref) ?? []
        setShown({
          printed: pages?.ofFile(shownHref),
          page: { positions: allPositions.current.flatMap((p, i) => files.includes(normalizeHref(p.href)) ? [p.locations.position ?? i + 1] : []) },
        })
        return
      }
      const view = [...container.current?.querySelectorAll<HTMLIFrameElement>('iframe') ?? []].find((iframe) =>
        iframe.style.visibility !== 'hidden' && iframe.getAttribute('aria-hidden') !== 'true' &&
        !!iframe.contentDocument && normalizeHref(fileIn(iframe.contentDocument) ?? '') === normalizeHref(shownHref))
      const win = view?.contentWindow, doc = view?.contentDocument
      if (!win || !doc?.body) return
      setShown({
        printed: pages && !pages.isEmpty ? pages.onScreen(shownHref, screenReport(win, doc)) : undefined,
        page: { href: shownHref, ...screenSpan(win, doc) },
      })
    })
    return () => window.cancelAnimationFrame(frame)
  }, [ready, locator, shownHref, settled, fixed, fileIn])

  /** Where the reader is: the first words on the page, so a mark finds them at any text size. */
  function here(): Place | undefined {
    const at = stableLocator.current ?? nav.current?.currentLocator
    return at && { locator: at, printed: shown.printed }
  }

  async function markFinished() {
    if (!apiPath) return false
    try {
      await api('PUT', `${apiPath}/state`, { status: 'finished' })
      reader?.progress.flush()
      setFinish(false)
      setAnnotationError('')
      return true
    } catch (e) {
      setAnnotationError((e as Error).message)
      return false
    }
  }

  // What read aloud asks of the book, always as it is now: it outlives many page turns.
  const aloudTint = palette.isDark ? 'rgba(224, 160, 74, 0.42)' : 'rgba(224, 160, 74, 0.38)'
  const aloudPages: EpubPages = {
    language,
    positions: () => allPositions.current,
    here: () => nav.current?.currentLocator ?? locator,
    page: (href) => [...container.current?.querySelectorAll<HTMLIFrameElement>('iframe') ?? []].find((iframe) =>
      iframe.style.visibility !== 'hidden' && iframe.getAttribute('aria-hidden') !== 'true' && !!iframe.contentDocument?.body &&
      normalizeHref(fileIn(iframe.contentDocument) ?? '') === normalizeHref(href))?.contentDocument ?? undefined,
    go: (to) => goTo(to),
    mark: (at) => nav.current?.applyDecorations(at ? [{
      id: 'read-aloud', locator: at, style: { type: DecorationStyleType.Highlight, enforceContrast: false, tint: aloudTint },
    }] : [], aloudGroup),
    chapters: reader?.book.contents ?? [],
  }
  const latestAloud = useRef(aloudPages)
  useEffect(() => { latestAloud.current = aloudPages })
  const aloud = useReadAloud(apiPath && ready ? () => {
    const now = () => latestAloud.current
    pauseMedia(container.current)
    const pages: EpubPages = {
      get language() { return now().language }, get chapters() { return now().chapters },
      positions: () => now().positions(), here: () => now().here(), page: (href) => now().page(href),
      go: (to) => now().go(to), mark: (at) => now().mark(at),
    }
    if (!narration.current.size) return Promise.resolve(epubSource(pages))
    const url = (path: string) => new URL(`${apiPath}/pub/${path.split('/').map(encodeURIComponent).join('/')}`, location.href).href
    return Promise.resolve(narrationSource(pages, narration.current, {
      url, read: async (path) => {
        const response = await fetch(url(path), { credentials: 'same-origin' })
        if (!response.ok) throw new Error('The book’s recording could not be opened.')
        return response.text()
      },
    }))
  } : undefined)

  const page = locator?.locations.position ?? Math.round((locator?.locations.totalProgression ?? 0) * total)
  if (reader) {
    const chapters = reader.book.contents ?? []
    const offer = reader.offer
    const notesBook = { ...reader.book, contents: chapters, highlights: highlights.live, marks: marks.records }
    const marksHere = marks.marks?.filter((mark) => markShown(shown.page, mark.locator)) ?? []
    /** A place in words: its printed page when it's the one being shown. */
    const placeName = (at: ReadingLocator) => markPlace(at, chapters, [])
    return <ReaderShell toggleControls={toggleControls} sideClicked={() => newTap('side')} title={reader.book.title || title} back={reader.back} page={page} total={total}
      rememberKey={reader.book.id} aloud={aloud}
      ready={ready} rtl={rtl} textSize={fixed ? undefined : stepSize} wheelTurns={fixed ? !fixedScrolls : settings.layout !== 'scroll'} turn={turn}
      ruler={rulerLines ? moveRuler : undefined}
      // Reading aloud moves the page itself.
      autoScroll={scrolls && aids.scroll && !aloud?.on ? <AutoScroll target={() => shownDocument()?.scrollingElement} next={() => turn(1)} /> : undefined}
      selectPassage={ready && apiPath ? selectPassage : undefined}
      selectionActive={Boolean(selection || draft)}
      bookSidebar={desktop ? {
        syncs: syncsWith(reader.book),
        reflow: !fixed,
        pageLabel: (next) => chapters.findLast((chapter) => chapter.startPosition > 0 && chapter.startPosition <= next)?.title,
        quotesAvailable: true, quotes: quotes.items, quoteError: quotes.error, quoteSaved: quotes.saved, removing: quotes.removing,
        removeQuote: (quote) => void quotes.remove(quote),
        openQuote: (quote) => {
          const target = Locator.deserialize(placeOf(quote))
          if (target) void jumpTo(target).then((ok) => { if (!ok) setAnnotationError('Could not find this quote in the current edition.') })
        },
        notes: {
          state: bookNotes, book: notesBook,
          pageTarget: (at) => ({
            kind: 'page', page: at,
            locator: (at === page ? stableLocator.current ?? locator : allPositions.current[at - 1])?.serialize() as ReadingLocator | undefined,
          }),
          go: ({ target }) => {
            const destination = target.kind === 'page'
              ? Locator.deserialize(target.locator) ?? allPositions.current[target.page - 1]
              : Locator.deserialize(target.locator)
            if (!destination) return
            void jumpTo(destination).then((ok) => {
              if (!ok) { setAnnotationError('Could not find the note’s location in this edition.'); return }
              setAnnotationError('')
              nav.current?.applyDecorations(target.kind === 'text' ? [{
                id: 'note-location', locator: destination,
                style: { type: DecorationStyleType.Highlight, enforceContrast: false, tint: 'rgba(100, 165, 213, 0.40)' },
              }] : [], noteJumpGroup)
            })
          },
        },
      } : undefined}
      marks={apiPath ? {
        state: marks, here: marksHere, place: placeName,
        current: ready && locator ? () => (stableLocator.current ?? locator).serialize() as ReadingLocator : undefined,
        jump: async (target) => {
          const destination = Locator.deserialize(target)
          if (!destination) return false
          const ok = await jumpTo(destination)
          if (ok && reader.offer) reader.resolve(false)
          return ok
        },
      } : undefined}
      jumpBack={back.target && {
        label: `Back to page ${back.target.printed ?? back.target.locator.locations.position ?? ''}`.trim(), go: goBack,
      }}
      printed={shown.printed} place={placeBook(reader.book, total || reader.book.pageCount)}
      progress={locator?.locations.totalProgression ?? 0} chapterProgress={fixed ? undefined : locator?.locations.progression}
      goTo={printedLabels.length ? { labels: printedLabels, go: (index) => {
        const target = printedPlace(index)
        if (target) void jumpTo(target)
      } } : undefined}
      palette={palette} warmth={warmthTint(settings.warmth)}
      seek={(next) => {
        const target = allPositions.current[next - 1]
        if (target) void jumpTo(target)
      }}
      seekPreview={(next) => chapters.findLast((chapter) => chapter.startPosition > 0 && chapter.startPosition <= next)?.title}
      contents={chapters.length ? { chapters, jump: jumpChapter } : undefined}
      openNotes={reader.start.notes}
      searchRequest={searchFor.request}
      search={apiPath ? (close) => <BookSearch key={searchFor.request} initial={searchFor.text} path={apiPath} open={(result) => {
        const target = Locator.deserialize(result.locator)
        if (!target) return
        close()
        void jumpTo(target).then((ok) => {
          // Mark the match until the next search (decorations re-anchor on the text context).
          if (ok) nav.current?.applyDecorations([{
            id: 'search-hit', locator: target,
            style: { type: DecorationStyleType.Highlight, enforceContrast: false, tint: 'rgba(224, 160, 74, 0.55)' },
          }], searchGroup)
        })
      }} /> : undefined}
      notes={(close) => <NotesPanel book={notesBook}
        jump={(locator) => {
          const place = Locator.deserialize(locator)
          if (place) void jumpTo(place)
          close()
        }}
        go={(item) => {
          const anchor = Locator.deserialize(item.value.locator)
          if (anchor) void jumpTo(anchor)
          close()
        }}
        edit={openNote} />}
      selection={selection && !draft ? <div className={styles.selectionActions}>
        <button className={styles.control} type="button" disabled={highlights.saving}
          onClick={() => { if (desktop) void saveQuote(selection); else void saveHighlight(newNote(selection)) }}>{desktop ? 'Quote' : 'Highlight'}</button>
        <button className={styles.control} type="button" onClick={() => {
          highlights.setError('')
          if (desktop) beginTextNote(selection)
          else setDraft(newNote(selection))
        }}>Note</button>
        {lookupTerm(selection.text?.highlight ?? '') && <button className={styles.control} type="button" disabled={wordLookup.busy}
          title={wordLookup.elsewhere && `Look up in ${wordLookup.elsewhere} (opens ${systemDictionary ? 'the app' : desktop ? 'your browser' : 'a new tab'})`}
          onClick={() => wordLookup.lookup(selection.text?.highlight ?? '', selectedSentence(container.current) ??
            sentenceAround(selection.text?.before ?? '', selection.text?.highlight ?? '', selection.text?.after ?? ''))}>Look up</button>}
        <button className={styles.control} type="button" disabled={wordLookup.busy}
          onClick={() => wordLookup.translate(selection.text?.highlight ?? '')}>Translate</button>
        {apiPath && <button className={styles.control} type="button" onClick={() => {
          const text = (selection.text?.highlight ?? '').replace(/\s+/g, ' ').trim().slice(0, 100)
          clearSelection()
          setSearchFor((current) => ({ text, request: current.request + 1 }))
        }}>Search</button>}
        <button className={styles.control} type="button" aria-label="Clear selection" onClick={clearSelection}>×</button>
      </div> : ready && apiPath && <button className={styles.control} type="button" title="Select passage (S)"
        onClick={selectPassage}>Select passage</button>}
      settings={<ReadingSettingsPanel settings={reader.chosenReading} update={reader.setReading} appDark={reader.appDark}
        typography={!fixed && reader.typography ? { ...reader.typography, bookFont } : undefined} bookFont={bookFont}
        managed={reader.typography?.managed} applyPreset={reader.applyReadingPreset}
        formatNote={desktop ? presentationCapabilities[fixed ? 'fixed' : 'epub'].note : undefined}
        pageScope={reader.pageThemeScope} bookOnly={reader.bookOnly}
        reset={reader.resetReading} isDefault={reader.readingIsDefault} chosen={reader.readingChosen} type={!fixed}>
        <label className={styles.option}>Pages
          <select data-setting="epub-pages" value={pageChoice} onChange={(e) => {
            const next = Number(e.target.value)
            setPageChoice(next)
            saveNumber('monterrey.epub.columns', next)
          }} disabled={!fixed && settings.layout === 'scroll'}>
            <option value={0}>Auto</option>
            <option value={1}>One page</option>
            <option value={2}>Two pages</option>
          </select>
        </label>
        {pageChoice === 0 && (fixed || settings.layout !== 'scroll') &&
          <p className="t-caption">Two pages side by side in landscape, on wide enough screens.</p>}
        {!fixed && settings.layout === 'scroll' &&
          <p className="t-caption">Two pages is available in Page turns, not Scroll.</p>}
        {!fixed && pageChoice === 2 && settings.layout !== 'scroll' &&
          <p className="t-caption">Falls back to one page if two don’t fit at this width and text size.</p>}
        {fixed && pageChoice === 2 &&
          <p className="t-caption">This book shows two pages only when the reader is wider than it is tall.</p>}
        {fixed && <>
          <label className={styles.option}>Fit
            <select value={view.fit} onChange={(e) => changeView({ fit: e.target.value as FixedFit, zoom: 1 })}>
              <option value="page">Whole page</option>
              <option value="width">Page width</option>
            </select>
          </label>
          <div className={styles.option}>
            <span>Zoom · {Math.round(view.zoom * 100)}%</span>
            <span className={styles.zoomButtons}>
              <button type="button" className={styles.control} aria-label="Zoom out" disabled={view.zoom <= 1}
                onClick={() => changeView({ ...view, zoom: zoomStep(view.zoom, -1) })}>−</button>
              <button type="button" className={styles.control} aria-label="Zoom in" disabled={view.zoom >= 4}
                onClick={() => changeView({ ...view, zoom: zoomStep(view.zoom, 1) })}>+</button>
              <button type="button" className={styles.control} disabled={view.zoom === 1}
                onClick={() => changeView({ ...view, zoom: 1 })}>Reset</button>
            </span>
          </div>
          <p className="t-caption">Scroll to see the rest of a page that’s bigger than the screen.</p>
        </>}
        <ReadingAidControls ruler={!fixed} scrolls={scrolls} />
      </ReadingSettingsPanel>}
      announcement={ready && offer ? resumePrompt(offer) : finish ? finishPrompt : undefined}
      notice={ready && offer ? <><ResumeNotice offer={offer}
        jump={() => {
          setAnnotationError('')
          const location = Locator.deserialize(offer.locator)
          if (!location) {
            setAnnotationError('Could not jump to this position.')
            return
          }
          void goTo(location, false).then((ok) => {
            if (ok) reader.resolve(true)
            else setAnnotationError('Could not jump to this position.')
          })
        }} stay={() => {
          setAnnotationError('')
          reader.resolve(false)
        }} />
        {annotationError && <p role="alert">{annotationError}</p>}
      </> : finish ? <FinishNotice bookId={reader.book.id} finish={markFinished} later={() => setFinish(false)} error={annotationError} />
        : annotationError && !draft ? <p role="alert">{annotationError}</p> : undefined}
    >
      <div ref={container} className={styles.epub} data-columns={columns} data-layout={fixed ? 'fixed' : undefined}
        role="region" aria-label="Book text" tabIndex={fixedScrolls ? 0 : undefined} data-reader-pan={fixedScrolls ? '' : undefined}
        // Beside the book's own frames, such as the space around a fixed page.
        onPointerDown={(event) => {
          touched.current = event.pointerType === 'touch' ? { x: event.clientX, y: event.clientY } : undefined
        }}
        // A chapter that has only just come up: Safari gives the first touch on it to the frame
        // instead of the page inside, which would otherwise never know of it.
        onPointerUp={(event) => {
          const from = touched.current
          if (!ready || !from || !(event.target instanceof HTMLIFrameElement) ||
            Math.hypot(event.clientX - from.x, event.clientY - from.y) > 10) return
          const page = event.currentTarget.getBoundingClientRect()
          tapAt(event.clientX - page.left, page.width, 'frame')
        }}
        onClick={(event) => {
          if (!ready || !touched.current) return
          const page = event.currentTarget.getBoundingClientRect()
          tapAt(event.clientX - page.left, page.width)
        }} />
      {error && <div className={styles.readerError} role="alert">
        <p>{error}</p>
        <button type="button" className={styles.control} onClick={() => {
          setError('')
          setReady(false)
          setRevision((n) => n + 1)
        }}>Retry</button>
      </div>}
      <p className={styles.sizeSaid} role="status">{sizeSaid && <span>{sizeSaid}</span>}</p>
      {passages && <PassageDialog passages={passages} close={() => setPassages(undefined)} apply={applyPassage} />}
      {highlights.error && !draft && <p className={styles.readerNotice} role="alert">{highlights.error}</p>}
      {wordLookup.overlay}
      {note && <NotePanel text={note.text} close={() => setNote(undefined)} go={note.target && (() => {
        const target = note.target
        setNote(undefined)
        if (target) void jumpTo(target)
      })} />}
      {picture && <ImageViewer key={picture.src} picture={picture} close={() => setPicture(undefined)} />}
      {draft && <HighlightDialog draft={draft}
        change={(next) => setDraft({ ...draft, ...next })} close={() => setDraft(undefined)}
        save={() => { void saveHighlight(draft) }} remove={() => { void saveHighlight(draft, true) }}
        saving={highlights.saving} error={highlights.error} />}
    </ReaderShell>
  }

  const pct = locator?.locations.totalProgression
  return <div className={demo.shell} data-reader-theme={demoTheme} data-theme={readerThemes[demoTheme].isDark ? 'paper-night' : 'paper'}>
    <header className={demo.top}>
      <select value={id} aria-label="Book" onChange={(e) => { setReady(false); setError(''); setId(e.target.value) }}>
        <option value="">Choose a book…</option>
        {entries.map((item) => <option key={item.id} value={item.id} disabled={!!item.error}>
          {item.title || item.path}{item.error ? ' (cannot open)' : ''}
        </option>)}
      </select>
      <span className={demo.title}>{title}</span>
      <select aria-label="Theme" value={demoTheme} onChange={(e) => setDemoTheme(e.target.value as ReaderThemeName)}>
        {Object.entries(readerThemes).map(([name, value]) => <option key={name} value={name}>{value.label}</option>)}
      </select>
      <button type="button" onClick={() => setDemoSize((size) => Math.max(0.7, +(size - 0.1).toFixed(1)))}>A−</button>
      <button type="button" onClick={() => setDemoSize((size) => Math.min(2, +(size + 0.1).toFixed(1)))}>A+</button>
    </header>
    {error && <p className={demo.error}>{error}</p>}
    <div ref={container} className={demo.page} />
    <footer className={demo.footer}>
      <div className={demo.track}><div className={demo.fill} style={{ width: `${(pct ?? 0) * 100}%` }} /></div>
      <div className={demo.footRow}>
        <span>{page ? `Page ${page} of ${total}` : ''}</span>
        <span>{pct != null ? `${(pct * 100).toFixed(1)}%` : ''}</span>
      </div>
      <details className={demo.debug}>
        <summary>Locator (S0.3.3)</summary>
        <textarea readOnly value={locator ? JSON.stringify(locator.serialize()) : ''} rows={3} data-testid="current-locator" />
        <textarea placeholder="Paste a Locator JSON and press Go" value={debugJump}
          onChange={(e) => setDebugJump(e.target.value)} rows={3} />
        <button type="button" onClick={() => {
          const target = Locator.deserialize(JSON.parse(debugJump))
          if (target) nav.current?.go(target, false, noop)
        }}>Go</button>
      </details>
    </footer>
  </div>
}
