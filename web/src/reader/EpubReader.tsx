// The authenticated EPUB reader and the locator harness share one Readium navigator.
import { DecorationStyleType, EpubNavigator, EpubPreferences, TextAlignment, type EpubNavigatorListeners } from '@readium/navigator'
import { HttpFetcher, Locator, LocatorLocations, Manifest, Publication } from '@readium/shared'
import { useCallback, useEffect, useEffectEvent, useRef, useState } from 'react'
import { api, bookPath, type Chapter, type ReadingLocator } from '../api'
import { readerThemes, type ReaderThemeName } from '../styles/tokens'
import demo from '../spike/SpikeReader.module.css'
import { loadForMeasuring, proseRatio, zerosFor } from './lineLength'
import { pageAnchor } from './pageAnchor'
import { selectionAnchor } from './selectionAnchor'
import { BookSearch } from './BookSearch'
import { NotesPanel } from './NotesPanel'
import { ReaderDialog } from './ReaderDialog'
import { ResumeNotice } from './ReaderOptions'
import { ReadingSettingsPanel } from './ReadingSettingsPanel'
import { fontFamily, fontScale, pagePalette, recordReading, resolve, warmthTint, type ReadingSettings } from './readingSettings'
import { marginChars } from './readingDefaults'
import { useMedia } from './useMedia'
import { epubColumns, SPREAD_QUERY } from './spreads'
import { applyView, defaultView, saveView, savedView, setPages, zoomStep, type FixedFit, type FixedView } from './fixedLayout'
import { ReaderShell } from './ReaderShell'
import type { BookReaderView } from './types'
import styles from './reader.module.css'

type Entry = { id: string; path: string; title?: string; error?: string }
type Highlight = { id: string; updatedAt: number; value: { locator?: unknown; color?: string; note?: string; deleted?: boolean } }
type Draft = { id: string; updatedAt: number; locator: Locator; note: string; color: string }
type PublicationPosition = { positions: unknown[] }

const highlightGroup = 'monterrey-highlights'
const searchGroup = 'monterrey-search'
const tints: Record<string, [string, string]> = {
  paper: ['#F0D9B8', '#523720'], rose: ['#F2CBC0', '#69423D'],
  sage: ['#D5E1B9', '#405139'], lavender: ['#E3D4EE', '#594865'],
}
const noop = () => {}
// Reduce Motion: turn pages without the slide.
const animatedTurns = () => !matchMedia('(prefers-reduced-motion: reduce)').matches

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

function preferencesFor(palette: { bg: string; ink: string; isDark: boolean }, s: ReadingSettings, columns?: number, fontSize?: number, fixed = false) {
  return new EpubPreferences({
    backgroundColor: palette.bg,
    textColor: palette.ink,
    fontFamily: fontFamily(s.font) ?? null,
    fontSize: fontSize ?? fontScale(s.textSize),
    lineHeight: s.lineHeight,
    // Margins are a line length (backlog R2.3): ts-toolkit measures characters in
    // the chosen font and narrows the column to fit; the gutter is only the edge.
    pageGutter: 24,
    optimalLineLength: zerosFor(marginChars[s.margins], fontFamily(s.font) ?? 'Literata'),
    maximalLineLength: zerosFor(marginChars[s.margins], fontFamily(s.font) ?? 'Literata'),
    minimalLineLength: 40, // two columns fall back to one below this
    textAlign: s.justify ? TextAlignment.justify : TextAlignment.start,
    hyphens: s.hyphens,
    scroll: !fixed && s.layout === 'scroll', // fixed-layout pages always turn
    ...(columns ? { columnCount: columns } : {}),
    selectionBackgroundColor: palette.isDark ? 'rgba(224,160,74,0.35)' : '#F0D9B8',
  })
}

function mergeHighlights(previous: Highlight[], remote: Highlight[]) {
  const records = new Map(previous.map((item) => [item.id, item]))
  for (const item of remote) {
    if ((records.get(item.id)?.updatedAt ?? 0) <= item.updatedAt) records.set(item.id, item)
  }
  return [...records.values()]
}

function newNote(locator: Locator): Draft {
  const id = Array.from(crypto.getRandomValues(new Uint8Array(16)),
    (byte) => byte.toString(16).padStart(2, '0')).join('')
  return { id, updatedAt: 0, locator, color: 'paper', note: '' }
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
    throw new Error('The publication could not be loaded.')
  }
  return response.json()
}

export default function EpubReader({ reader }: { reader?: BookReaderView }) {
  const bookId = reader?.book.id
  const apiPath = bookId ? bookPath(bookId) : undefined
  const progress = reader?.progress
  const saved = reader?.initial
  const startChapter = reader?.start.chapter
  const startPage = reader?.start.page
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
  const [highlights, setHighlights] = useState<Highlight[]>([])
  const [selection, setSelection] = useState<Locator>()
  const [draft, setDraft] = useState<Draft>()
  const [saving, setSaving] = useState(false)
  const [finish, setFinish] = useState(false)
  const selections = useRef<Highlight[]>([])
  const container = useRef<HTMLDivElement>(null)
  const nav = useRef<EpubNavigator | null>(null)
  const allPositions = useRef<Locator[]>([])
  const appliedPreferences = useRef('')
  // The place to return to after a reflow (backlog R3.3): the first words on the
  // page when the reader last turned to it. Positions reported while the layout
  // changes, or while returning to it, don't move it, so a run of setting
  // changes keeps the same passage in view.
  const stableLocator = useRef<Locator | undefined>(undefined)
  const resizing = useRef(false)
  const release = useRef<number | undefined>(undefined)
  /** Returns to the anchor, then tracks the reader's position again. */
  const returnToPlace = useCallback((navigator: EpubNavigator | null) => {
    const anchor = stableLocator.current
    const done = () => {
      window.clearTimeout(release.current)
      release.current = window.setTimeout(() => { resizing.current = false }, 300)
    }
    if (anchor && navigator && nav.current === navigator) navigator.go(anchor, false, done)
    else done()
  }, [])
  const rtl = reader?.book.readingDirection === 'rtl'
  const landscape = useMedia(SPREAD_QUERY)
  const columns = epubColumns(pageChoice, landscape, !fixed && reader?.reading.layout === 'scroll')
  const settings = reader?.reading ?? demoSettings
  const palette = reader ? pagePalette(settings.pageTheme, reader.appDark) : readerThemes[demoTheme]
  const fontSize = reader ? undefined : demoSize

  // Line lengths are measured in the reading font; re-apply once it has loaded.
  const family = fontFamily(settings.font) ?? 'Literata'
  const [measured, setMeasured] = useState(() => proseRatio(family) !== undefined)
  useEffect(() => {
    if (proseRatio(family) !== undefined) return
    let live = true
    void loadForMeasuring(family).then(() => { if (live) setMeasured((m) => !m) })
    return () => { live = false }
  }, [family])
  const preferencesKey = JSON.stringify([palette.bg, palette.ink, settings, fontSize, bookId ? columns : null, measured])
  const columnsNow = useEffectEvent(() => columns)
  const initialPreferences = useEffectEvent(() => {
    appliedPreferences.current = preferencesKey
    return preferencesFor(palette, settings, bookId ? columns : undefined, fontSize, fixed)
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

  const loadHighlights = useCallback(async (signal?: AbortSignal) => {
    if (!apiPath) return
    const remote = await api<Highlight[]>('GET', `${apiPath}/highlights`, undefined, { signal })
    if (!signal?.aborted) setHighlights((previous) => mergeHighlights(previous, remote))
  }, [apiPath])

  function clearSelection() {
    for (const frame of container.current?.querySelectorAll('iframe') ?? []) {
      frame.contentDocument?.getSelection()?.removeAllRanges()
    }
    setSelection(undefined)
  }

  function openNote(item: Highlight) {
    const location = Locator.deserialize(item.value.locator)
    if (location) {
      setAnnotationError('')
      setDraft({ id: item.id, updatedAt: item.updatedAt, locator: location,
        color: item.value.color ?? 'paper', note: item.value.note ?? '' })
    }
  }

  async function saveHighlight(note: Draft, deleted = false) {
    if (!apiPath || saving) return
    setSaving(true)
    setAnnotationError('')
    try {
      const change = deleted ? { deleted: true } :
        { locator: note.locator.serialize(), note: note.note.trim(), color: note.color }
      const result = await api<Highlight>('PUT', `${apiPath}/highlights/${encodeURIComponent(note.id)}`, {
        ...change, updatedAt: Math.max(Date.now(), note.updatedAt + 1),
      })
      setHighlights((previous) => mergeHighlights(previous, [result]))
      clearSelection()
      setDraft(undefined)
    } catch (e) {
      setAnnotationError((e as Error).message)
    } finally {
      setSaving(false)
    }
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
    let previousPosition: number | undefined
    let turnedAt = 0
    let finishOffered = false
    let active = false
    // StrictMode creates a distinct host for each navigator while a previous one is closing.
    const host = document.createElement('div')
    host.className = apiPath ? styles.epubHost : demo.host
    container.current.appendChild(host)
    const refresh = () => { void loadHighlights(signal).catch(() => {}) }
    const visibility = () => { if (!document.hidden) refresh() }
    if (apiPath) {
      refresh()
      document.addEventListener('visibilitychange', visibility)
    }
    const poll = apiPath ? window.setInterval(refresh, 30_000) : undefined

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
      const publication = new Publication({ manifest, fetcher: new HttpFetcher(undefined, manifestUrl) })
      const positions = rawPositions.positions.map(Locator.deserialize).filter((p): p is Locator => !!p)
      allPositions.current = positions
      const manual = new URLSearchParams(location.search).get('loc')
      let initial = apiPath
        ? atChapter(positions, startChapter, startPage) ?? Locator.deserialize(saved)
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
        frameLoaded: noop,
        positionChanged: (l) => {
          if (signal.aborted) return
          setLocator(l)
          if (!resizing.current) {
            stableLocator.current = l
            // The words at the top of the page, once it has painted.
            requestAnimationFrame(() => {
              if (!resizing.current && stableLocator.current === l) stableLocator.current = pageAnchor(l, host) ?? l
            })
          }
          if (active) progress?.observe(l.serialize() as ReadingLocator)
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
          const width = apiPath ? host.clientWidth : window.innerWidth
          const region = width * (apiPath ? 0.12 : 1 / 3)
          if (e.x < region || e.x > width - region) {
            if ((e.x > width - region) !== rtl) navigator?.goForward(animatedTurns(), noop)
            else navigator?.goBackward(animatedTurns(), noop)
            return true
          }
          return false
        },
        click: () => false, zoom: noop, miscPointer: noop, scroll: noop,
        customEvent: noop, handleLocator: () => false,
        textSelected: (selected) => {
          if (apiPath && !signal.aborted) {
            setSelection(selected.locator && selected.text ? selectionAnchor(selected.locator, selected.text, host) : undefined)
          }
        },
        contentProtection: noop, contextMenu: noop, peripheral: noop,
      }

      navigator = new EpubNavigator(host, publication, listeners, positions, initial, {
        preferences: initialPreferences(), defaults: {},
        injectables: {
          rules: [
            {
              resources: [/\.x?html$/i, /.*/],
              append: [{ as: 'link', rel: 'stylesheet', url: `${location.origin}/fonts/reader-fonts.css` }],
            },
          ],
          allowedDomains: [location.origin],
        },
      })
      nav.current = navigator
      await navigator.load()
      if (signal.aborted) return
      active = Boolean(apiPath)
      if (apiPath) {
        navigator.registerDecorationObserver(highlightGroup, {
          onDecorationActivated: (event) => {
            const item = selections.current.find((record) => record.id === event.decoration.id)
            if (item) openNote(item)
            return !!item
          },
        })
        if (navigator.currentLocator) progress?.observe(navigator.currentLocator.serialize() as ReadingLocator)
        progress?.opened()
      } else {
        ;(window as unknown as { __nav?: EpubNavigator }).__nav = navigator
      }
      setTitle(manifest.metadata.title.getTranslation() ?? '')
      setTotal(positions.length)
      setReady(true)
      if (fixed) setPages(navigator, columnsNow())
      showView(navigator)
    })().catch((e) => { if (!signal.aborted) setError((e as Error).message) })

    return () => {
      controller.abort()
      if (poll !== undefined) window.clearInterval(poll)
      document.removeEventListener('visibilitychange', visibility)
      if (nav.current === navigator) nav.current = null
      void navigator?.destroy().catch(() => {})
      host.remove()
    }
  }, [id, apiPath, loadHighlights, progress, saved, startChapter, startPage, revision, rtl, showView, fixed])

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
    stableLocator.current ??= navigator.currentLocator
    resizing.current = true
    void navigator.submitPreferences(preferencesFor(palette, settings, bookId ? columns : undefined, fontSize, fixed))
      .then(() => fixed ? showView(navigator) : returnToPlace(navigator))
      .catch(() => { resizing.current = false })
  }, [ready, palette, settings, fontSize, columns, bookId, preferencesKey, returnToPlace, fixed, showView])

  useEffect(() => {
    selections.current = highlights
    if (!apiPath || !ready) return
    nav.current?.applyDecorations(highlights.flatMap((record) => {
      const location = Locator.deserialize(record.value.locator)
      if (!location || record.value.deleted) return []
      return [{
        id: record.id, locator: location,
        style: {
          type: DecorationStyleType.Highlight, enforceContrast: false,
          tint: (tints[record.value.color ?? 'paper'] ?? tints.paper)[palette.isDark ? 1 : 0], expand: 2,
        },
      }]
    }), highlightGroup)
  }, [apiPath, highlights, palette.isDark, ready])

  useEffect(() => {
    if (bookId) return
    const key = (e: KeyboardEvent) => {
      if ((e.target as Element | null)?.closest?.('textarea, select, input')) return
      if (e.key === 'ArrowRight') nav.current?.goForward(animatedTurns(), noop)
      if (e.key === 'ArrowLeft') nav.current?.goBackward(animatedTurns(), noop)
    }
    window.addEventListener('keydown', key)
    return () => window.removeEventListener('keydown', key)
  }, [bookId])

  function turn(step: number) {
    clearSelection()
    if (step > 0) nav.current?.goForward(animatedTurns(), noop)
    else nav.current?.goBackward(animatedTurns(), noop)
  }

  function jumpChapter(chapter: Chapter) {
    const target = atChapter(allPositions.current, chapter.href, chapter.startPosition)
    if (target) nav.current?.go(target, false, noop)
  }

  async function markFinished() {
    if (!apiPath) return
    try {
      await api('PUT', `${apiPath}/state`, { status: 'finished' })
      setFinish(false)
      setAnnotationError('')
    } catch (e) {
      setAnnotationError((e as Error).message)
    }
  }

  const page = locator?.locations.position ?? Math.round((locator?.locations.totalProgression ?? 0) * total)
  if (reader) {
    const chapters = reader.book.contents ?? []
    const offer = reader.offer
    const notes = highlights.filter((item) => !item.value.deleted)
    return <ReaderShell title={reader.book.title || title} back={reader.back} page={page} total={total}
      rememberKey={reader.book.id}
      ready={ready} rtl={rtl} wheelTurns={fixed ? !fixedScrolls : settings.layout !== 'scroll'} turn={turn}
      palette={palette} warmth={warmthTint(settings.warmth)}
      seek={(next) => {
        const target = allPositions.current[next - 1]
        if (target) nav.current?.go(target, false, noop)
      }}
      seekPreview={(next) => chapters.findLast((chapter) => chapter.startPosition > 0 && chapter.startPosition <= next)?.title}
      contents={chapters.length ? { chapters, jump: jumpChapter } : undefined}
      openNotes={reader.start.notes}
      search={apiPath ? (close) => <BookSearch path={apiPath} open={(result) => {
        const target = Locator.deserialize(result.locator)
        if (!target) return
        close()
        nav.current?.go(target, false, noop)
        // Mark the match until the next search (decorations re-anchor on the text context).
        nav.current?.applyDecorations([{
          id: 'search-hit', locator: target,
          style: { type: DecorationStyleType.Highlight, enforceContrast: false, tint: 'rgba(224, 160, 74, 0.55)', expand: 2 },
        }], searchGroup)
      }} /> : undefined}
      notes={(close) => <NotesPanel records={notes} chapters={chapters} pageCount={reader.book.pageCount}
        title={reader.book.title} authors={reader.book.authors}
        go={(item) => {
          const anchor = Locator.deserialize(item.value.locator)
          if (anchor) nav.current?.go(anchor, false, noop)
          close()
        }}
        edit={(item) => openNote(item as Highlight)} />}
      selection={selection && !draft && <div className={styles.selectionActions}>
        <button className={styles.control} type="button" disabled={saving}
          onClick={() => { void saveHighlight(newNote(selection)) }}>Highlight</button>
        <button className={styles.control} type="button" onClick={() => {
          setAnnotationError('')
          setDraft(newNote(selection))
        }}>Note</button>
        <button className={styles.control} type="button" aria-label="Clear selection" onClick={clearSelection}>×</button>
      </div>}
      settings={<ReadingSettingsPanel settings={settings} update={reader.setReading} appDark={reader.appDark}
        reset={reader.resetReading} isDefault={reader.readingIsDefault} type={!fixed}>
        <label className={styles.option}>Pages
          <select value={pageChoice} onChange={(e) => {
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
      </ReadingSettingsPanel>}
      notice={ready && offer ? <><ResumeNotice offer={offer}
        jump={() => {
          setAnnotationError('')
          const location = Locator.deserialize(offer.locator)
          if (!location) {
            setAnnotationError('Could not jump to this position.')
            return
          }
          nav.current?.go(location, false, (ok) => {
            if (ok) reader.resolve(true)
            else setAnnotationError('Could not jump to this position.')
          })
        }} stay={() => {
          setAnnotationError('')
          reader.resolve(false)
        }} />
        {annotationError && <p role="alert">{annotationError}</p>}
      </> : finish ? <>
        <p>You reached the last page.</p>
        {annotationError && <p role="alert">{annotationError}</p>}
        <div className={styles.noticeActions}>
          <button type="button" className={styles.control} onClick={() => { void markFinished() }}>Mark as finished</button>
          <button type="button" className={styles.control} onClick={() => setFinish(false)}>Later</button>
        </div>
      </> : annotationError && !draft ? <p role="alert">{annotationError}</p> : undefined}
    >
      <div ref={container} className={styles.epub} data-columns={columns} data-layout={fixed ? 'fixed' : undefined} />
      {error && <div className={styles.readerError} role="alert">
        <p>{error}</p>
        <button type="button" className={styles.control} onClick={() => {
          setError('')
          setReady(false)
          setRevision((n) => n + 1)
        }}>Retry</button>
      </div>}
      {draft && <ReaderDialog title={draft.updatedAt ? 'Edit highlight' : 'Add note'} close={() => setDraft(undefined)}>
        <form className={styles.noteForm} onSubmit={(event) => {
          event.preventDefault()
          void saveHighlight(draft)
        }}>
          <blockquote>{draft.locator.text?.highlight}</blockquote>
          <label>Note
            <textarea value={draft.note} maxLength={3500} onChange={(e) => setDraft({ ...draft, note: e.target.value })} />
          </label>
          <label>Color
            <select value={draft.color} onChange={(e) => setDraft({ ...draft, color: e.target.value })}>
              {Object.keys(tints).map((color) => <option key={color} value={color}>{color}</option>)}
            </select>
          </label>
          {annotationError && <p role="alert">{annotationError}</p>}
          <div className={styles.noticeActions}>
            {draft.updatedAt > 0 && <button className={styles.control} type="button"
              disabled={saving} onClick={() => { void saveHighlight(draft, true) }}>Delete</button>}
            <button className={styles.control} type="button" onClick={() => setDraft(undefined)}>Cancel</button>
            <button className={styles.control} type="submit" disabled={saving}>Save</button>
          </div>
        </form>
      </ReaderDialog>}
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
