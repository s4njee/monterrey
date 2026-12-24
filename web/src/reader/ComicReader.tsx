import { Fragment, useEffect, useEffectEvent, useLayoutEffect, useMemo, useRef, useState, type CSSProperties, type MouseEvent, type PointerEvent } from 'react'
import { desktop, onCommand } from '../platform'
import { api, bookPath, errorMessage, readerHref } from '../api'
import { comicGroups, comicImageURL, comicLocator, comicTurnTarget, comicWidth, pageAspect, lookFilter, pageFailure, pagePart, plainLook, restoreComic, rotatedStyle, sharpenKernel, type ComicFit, type ComicLayout, type ComicManifest, type ComicPage, type ComicView } from './comicPages'
import type { PagedBook } from './pagedBook'
import { retryLocalPdf } from '../desktopPdfIndex'
import { comicPairs, displayOrder, isWebtoon, shiftAt, SPREAD_QUERY, stripWidth, wideParts, type StripWidth, type WidePages, type WidePart } from './spreads'
import { useMedia } from './useMedia'
import { ReaderShell } from './ReaderShell'
import { ReadingAidControls } from './ReadingAidControls'
import { AutoScroll } from './AutoScroll'
import { turnPage, useReadingAids } from './readingAids'
import { useJumpBack } from './jumpBack'
import { markPlace, markShown } from './marks'
import { useMarks } from './useMarks'
import { pageLabels } from './printedPages'
import { placeBook } from './readingPlace'
import { tapZone } from './tapZones'
import { FinishNotice, ResumeNotice, finishPrompt, resumePrompt } from './ReaderOptions'
import { zoomStep } from './fixedLayout'
import { ReadingSettingsPanel } from './ReadingSettingsPanel'
import { LocalCbrPage } from './LocalCbrPage'
import { ComicPageImage } from './ComicPageImage'
import { UpscaledComicImage, useMangaUpscale } from './mangaUpscale'
import { ComicThumbnails } from './ComicThumbnails'
import { comicViewWriter, loadComicView, rememberSeriesDirection, rememberSeriesView } from './comicView'
import { PdfContents } from './PdfContents'
import { PdfSearch } from './PdfSearch'
import { PdfPasswordDialog } from './PdfPasswordDialog'
import { PdfPageText, type PdfPageWords } from './PdfPageText'
import { RecognitionControls } from './RecognitionControls'
import { useRecognition } from './recognition'
import { serverFinder } from './pdfText'
import { presentationCapabilities } from './typography'
import type { PdfHit } from './pdfText'
import { pdfSource, type PdfPages } from './pdfAloud'
import { useReadAloud } from './useReadAloud'
import { useWordLookup } from './useWordLookup'
import { useQuotes } from './useQuotes'
import { notePage } from './bookNotesData'
import { useBookNotes } from './useBookNotes'
import { PdfMarks } from './pdfQuotes'
import { NotesPanel } from './NotesPanel'
import { highlightPage, pdfHighlightAt } from './pdfHighlights'
import { useHighlights } from './useHighlights'
import { placeOf, syncsWith } from './quotes'
import { usePdfHighlights } from './usePdfHighlights'
import { pagePalette, warmthTint } from './readingSettings'
import { darkPdfColours } from './pdfColours'
import { pageCrop, savedCrop, saveCrop } from './pdfCrop'
import { PdfCropControls } from './PdfCropControls'
import { backgroundColor, trimmed, usePageEdges, type ComicBackground, type Crop } from './comicEdges'
import { usePanels } from './panels'
import { loupeAt, loupeSize, type Loupe } from './loupe'

const magnifierKey = 'monterrey.comic.magnifier'
import { readerThemes } from '../styles/tokens'
import type { BookReaderView } from './types'
import styles from './reader.module.css'

const sameIndex = (a: number, b: number) => a === b
type Point = { x: number; y: number }
const distance = (a: Point, b: Point) => Math.hypot(a.x - b.x, a.y - b.y)

function ComicImage({ page, width, lazy, enhanced, onLoad }: {
  page: ComicPage; width: number; lazy: boolean; enhanced?: string; onLoad?: () => void
}) {
  const source = comicImageURL(page, width)
  const [failure, setFailure] = useState('')
  const [reason, setReason] = useState<{ url: string; message: string }>()
  const [retry, setRetry] = useState(0)
  const url = retry ? `${source}&retry=${retry}` : source
  useEffect(() => {
    if (!desktop || failure !== url) return
    const controller = new AbortController()
    // An img error doesn't expose the response. Ask the local API for its
    // explanation only after a failed load and leave successful reads alone.
    fetch(url, { signal: controller.signal }).then(async (response) => {
      if (response.ok) {
        await response.body?.cancel()
        return
      }
      const data = await response.json().catch(() => undefined)
      if (!controller.signal.aborted) setReason({ url, message: errorMessage(response.status, data, '') })
    }).catch(() => {})
    return () => controller.abort()
  }, [failure, url])
  return <div className={styles.comicPage} data-comic-page={page.index + 1}
    style={{ width, aspectRatio: pageAspect(page) }}>
    {failure === url ? <div className={styles.comicPageError}>
      <p role="alert">{reason?.url === url ? reason.message : pageFailure(page.href)}</p>
      <button className={styles.control} type="button" onClick={() => setRetry((n) => n + 1)}>Retry page {page.index + 1}</button>
    </div> : <div className={styles.comicPicture} style={rotatedStyle(page, width)}>
      <ComicPageImage url={url} href={page.href} alt={`Comic page ${page.index + 1}`} lazy={lazy} onError={() => setFailure(url)}
        onLoad={onLoad} crop={page.crop} />
      <UpscaledComicImage url={enhanced} crop={page.crop} />
    </div>}
  </div>
}

async function openComic(id: string, signal: AbortSignal): Promise<PagedBook> {
  const manifest = await api<ComicManifest>('GET', `${bookPath(id)}/pages`, undefined, { signal })
  const cbr = desktop && manifest.localCbr
  // Its size is known once a page has arrived.
  const arrived = manifest.streamed ? () => { dispatchEvent(new Event('monterrey:comic-extraction')) } : undefined
  const preview = (page: ComicPage) => <ComicPageImage url={comicImageURL(page, 160, 1)}
    href={page.href} alt="" lazy={false} onError={() => undefined} />
  return {
    manifest,
    renderPage: (page, width, lazy, _match, enhanced) => cbr
      ? <LocalCbrPage id={id} page={page} width={width} lazy={lazy} format={manifest.comicSource} enhanced={enhanced} />
      : <ComicImage page={page} width={width} lazy={lazy} enhanced={enhanced} onLoad={arrived} />,
    preview,
    prefetch: (page, width) => {
      // The server sends a resized AVIF page as JPEG, so it is fetched ahead like
      // any other (B8.4). The desktop decodes AVIF itself: not ahead of the reader.
      if (cbr || (desktop && /\.avif$/i.test(page.href ?? ''))) return
      const image = new Image()
      if (arrived) image.onload = arrived
      image.src = comicImageURL(page, width)
    },
    locator: comicLocator,
    restore: restoreComic,
    close: () => undefined,
  }
}

function savedLayout(id: string): ComicLayout {
  try {
    const value = localStorage.getItem(`monterrey.comic.layout.${id}`)
    if (value === 'single' || value === 'spread' || value === 'scroll') return value
  } catch {
    // Settings work for this session without storage.
  }
  return 'auto'
}

/** Comics and PDFs: books read a page at a time (see PagedBook). */
export default function ComicReader(props: BookReaderView) {
  const { book, progress, offer, resolve, start, initial } = props
  const pdf = book.format === 'pdf'
  const wordLookup = useWordLookup(undefined, book.id)
  const kept = useHighlights(pdf ? book.id : undefined)
  const quotes = useQuotes(kept)
  const marks = useMarks(book.stream ? undefined : book.id)
  const bookNotes = useBookNotes(book.stream ? undefined : book.id, marks, kept)
  const back = useJumpBack<number>(sameIndex)
  const [focusedQuote, setFocusedQuote] = useState<string>()
  const aids = useReadingAids()
  const viewport = useRef<HTMLDivElement>(null)
  const scrollPages = useRef<HTMLDivElement>(null)
  const [paged, setPaged] = useState<PagedBook>()
  const [pdfQuery, setPdfQuery] = useState('')
  const [pdfMatch, setPdfMatch] = useState<PdfHit>()
  /** What read aloud is saying (B15.5). */
  const [spoken, setSpoken] = useState<PdfHit>()
  const [password, setPassword] = useState<{ attempt: number; incorrect: boolean; submit: (value: string) => void; cancel: () => void }>()
  const [passwordCancelled, setPasswordCancelled] = useState(false)
  const manifest = paged?.manifest
  const [error, setError] = useState('')
  const [revision, setRevision] = useState(0)
  const [index, setIndex] = useState(0)
  const [chosenLayout, setLayout] = useState<ComicLayout>(() => pdf ? savedLayout(book.id) : 'auto')
  // A webtoon reads as one long strip: Auto scrolls it (B8.2).
  const webtoon = useMemo(() => !pdf && isWebtoon(manifest?.pages ?? []), [pdf, manifest])
  const layout: ComicLayout = chosenLayout === 'auto' && webtoon ? 'scroll' : chosenLayout
  const [strip, setStrip] = useState<StripWidth>()
  const [direction, setDirection] = useState<ComicView['direction']>('book')
  const [fitMode, setFitMode] = useState<ComicFit>(() => {
    if (pdf && desktop) try {
      const value = localStorage.getItem(`monterrey.pdf.fit.${book.id}`)
      if (value === 'width' || value === 'height') return value
    } catch { /* optional device storage */ }
    return 'page'
  })
  const [zoom, setZoom] = useState(1)
  const [background, setBackground] = useState<ComicBackground>('theme')
  const [trim, setTrim] = useState(false)
  const [crop, setCrop] = useState(() => pdf ? savedCrop(book.id) : undefined)
  const [look, setLook] = useState(plainLook)
  const [panelMode, setPanelMode] = useState(false)
  // The magnifier (B8.10) is a tool for this device, not a choice per comic.
  const [magnifier, setMagnifier] = useState(() => {
    try { return localStorage.getItem(magnifierKey) === '1' } catch { return false }
  })
  const [loupe, setLoupe] = useState<Loupe>()
  const loupeTouched = useRef(false)
  // Pairs moved by a page, and what a wide page does shown alone (B8.8).
  const [shifts, setShifts] = useState<number[]>([])
  const [wide, setWide] = useState<WidePages>('whole')
  const [part, setPart] = useState(0)
  const [comicError, setComicError] = useState('')
  const [geometry, setGeometry] = useState<([number, number] | null)[]>([])
  const [siblings, setSiblings] = useState<{ previous?: string; next?: string }>()
  const [changingComic, setChangingComic] = useState(false)
  const [keeping, setKeeping] = useState(false)
  const [placing, setPlacing] = useState<'sending' | 'sent'>()
  const [thumbnails, setThumbnails] = useState(false)
  const thumbnailsButton = useRef<HTMLButtonElement>(null)
  const settingsWriter = useMemo(() => comicViewWriter(book.id, setComicError), [book.id])
  /** Saves this comic's view with one or more choices changed. */
  function saveView(change: Partial<ComicView>) {
    settingsWriter.update({ layout: chosenLayout, direction, fit: fitMode, zoom, background, trim, shifts, wide, strip, look, panels: panelMode, ...change })
    rememberSeriesView(book, { layout: change.layout, fit: change.fit })
  }
  const [size, setSize] = useState({ width: 0, height: 0 })
  const [finish, setFinish] = useState(false)
  const [finishError, setFinishError] = useState('')
  const seenIndex = useRef<number | undefined>(undefined)
  const finishOffered = useRef(false)
  const pointers = useRef(new Map<number, Point>())
  /** Whether the last press was a mouse's: a click doesn't say in every browser. */
  const mouse = useRef(true)
  const toggleControls = useRef<(() => void) | null>(null)
  const zoomFactor = useRef(1)
  const zoomAnchor = useRef<{ x: number; y: number; scrollX: number; scrollY: number } | undefined>(undefined)
  const scrollingFrame = useRef<number | undefined>(undefined)
  const ignoreScroll = useRef(false)
  const measuredPages = useMemo(() => manifest?.pages.map((page) => {
    const measured = geometry[page.index]
    return measured ? { ...page, width: measured[0], height: measured[1], spread: measured[0] > measured[1] } : page
  }) ?? [], [manifest, geometry])
  // Borders and the edge colour are read from the pages near this one (B8.7).
  const edges = usePageEdges(measuredPages, index, !pdf && (trim || background === 'edge'))
  const pages = useMemo(() => trim ? measuredPages.map((page) => trimmed(page, edges[page.index]?.crop))
    : crop?.on ? measuredPages.map((page) => trimmed(page, pageCrop(crop.crop, page.index + 1))) : measuredPages,
  [measuredPages, trim, edges, crop])
  const rtl = direction === 'book' ? manifest?.readingDirection === 'rtl' : direction === 'rtl'
  const landscape = useMedia(SPREAD_QUERY)
  const pairs = comicPairs(layout, landscape, size.width)
  const needGeometry = Boolean(manifest?.localCbr || manifest?.streamed)
  const groups = useMemo(() => comicGroups(pages, pairs, needGeometry, shifts), [pages, pairs, needGeometry, shifts])
  const groupIndex = groups.findIndex((group) => group.includes(index))
  const visible = groups[groupIndex] ?? []
  // Panel by panel (B8.11): a page shown alone steps through its panels, once found.
  const panelsOf = usePanels(measuredPages, index, panelMode && !pdf && layout !== 'scroll', rtl)
  const partsOf = (number: number): (WidePart | Crop)[] => {
    if (layout === 'scroll' || pdf || (groups.find((g) => g.includes(number))?.length ?? 1) > 1) return ['whole']
    const sides = wideParts(pages[number]?.spread ?? false, pairs, wide, rtl)
    const panels = panelMode && sides.length === 1 ? panelsOf(number) : undefined
    return panels?.length ? panels : sides
  }
  const parts = partsOf(index)
  const shownPart = parts[Math.min(part, parts.length - 1)]
  const shown = (number: number) => visible.length !== 1 ? pages[number]
    : typeof shownPart === 'string' ? pagePart(pages[number], shownPart) : trimmed(measuredPages[number], shownPart)
  const pageCount = pages.length
  const palette = pagePalette(props.reading.pageTheme, props.appDark, desktop ? props.reading.warmth : 0, props.reading.pageColors)
  const darkPages = pdf && props.reading.darkPdf && palette.isDark
  const viewBackground = pdf ? undefined
    : backgroundColor(background, edges[visible[0] ?? index]?.color, readerThemes.paper.bg)
  const ready = Boolean(pageCount && size.width)
  const forward = comicTurnTarget(layout, groups, groupIndex, index, pageCount, 1)
  const upscale = useMangaUpscale(desktop && book.desktop?.local && !pdf ? book.id : undefined,
    index, forward === index ? undefined : forward, ready, viewport)
  const canPan = zoom > 1 || fitMode !== 'page' || layout === 'scroll'

  function changeDirection(next: ComicView['direction']) {
    setDirection(next)
    saveView({ direction: next })
    rememberSeriesDirection(book, next)
  }
  const menuDirection = useEffectEvent((next: ComicView['direction']) => {
    if (ready) changeDirection(next)
  })
  useEffect(() => {
    if (!desktop || pdf) return
    const off = (['rtl', 'ltr', 'book'] as const).map((direction) =>
      onCommand(`comic-direction-${direction}`, () => menuDirection(direction)))
    return () => { for (const stop of off) stop() }
  }, [pdf])

  useEffect(() => {
    if (pdf) return
    const flush = () => { void settingsWriter.flush() }
    addEventListener('pagehide', flush)
    return () => { removeEventListener('pagehide', flush); flush() }
  }, [pdf, settingsWriter])

  useEffect(() => {
    if (pdf || !desktop || !book.desktop?.local) return
    const controller = new AbortController()
    api<typeof siblings>('GET', `/api/local/comics/${encodeURIComponent(book.id)}/siblings`, undefined, { signal: controller.signal })
      .then((result) => { if (!controller.signal.aborted) setSiblings(result) }).catch(() => {})
    return () => controller.abort()
  }, [book.id, book.desktop?.local, pdf])

  useEffect(() => {
    if (!desktop || !needGeometry) return
    const controller = new AbortController()
    let timer: number | undefined
    let previous = ''
    async function poll() {
      clearTimeout(timer)
      try {
        const result = await api<{ sizes: ([number, number] | null)[]; pending: boolean }>('GET',
          `/api/local/comics/${encodeURIComponent(book.id)}/geometry`, undefined, { signal: controller.signal })
        if (controller.signal.aborted) return
        const signature = JSON.stringify(result.sizes)
        if (signature !== previous) {
          previous = signature
          setGeometry(result.sizes)
        }
        if (result.pending) timer = window.setTimeout(() => { void poll() }, 300)
      } catch { /* Page errors are reported by the extraction controls. */ }
    }
    const retry = () => { void poll() }
    retry()
    addEventListener('monterrey:comic-extraction', retry)
    return () => { controller.abort(); clearTimeout(timer); removeEventListener('monterrey:comic-extraction', retry) }
  }, [book.id, needGeometry])

  useEffect(() => {
    const controller = new AbortController()
    let opened: PagedBook | undefined
    const open = pdf
      ? import('./pdfBook').then(({ openPdf }) => openPdf(book.id, controller.signal, (error) => {
        if (!controller.signal.aborted) {
          setPaged(undefined)
          setError(error.message)
        }
      }, (respond, incorrect) => {
        if (controller.signal.aborted) return
        setPassword((previous) => ({
          attempt: (previous?.attempt ?? 0) + 1,
          incorrect,
          submit: (value) => respond(value),
          cancel: () => {
            setPassword(undefined)
            setPasswordCancelled(true)
            controller.abort()
          },
        }))
      }))
      : openComic(book.id, controller.signal)
    const preferences = pdf ? undefined
      : loadComicView(book.id, controller.signal, { libraryId: book.libraryId, series: book.series })
    open.then(async (result) => {
      const view = await preferences
      if (controller.signal.aborted) {
        result.close()
        return
      }
      opened = result
      setPassword(undefined)
      const pages = result.manifest.pages
      if (!pages.length) {
        setError(pdf ? 'This PDF has no pages.' : 'This comic has no readable pages.')
        return
      }
      if (view) {
        setLayout(view.layout)
        setDirection(view.direction)
        setFitMode(view.fit)
        zoomFactor.current = view.zoom
        setZoom(view.zoom)
        setBackground(view.background ?? 'theme')
        setTrim(view.trim ?? false)
        setLook({ ...plainLook, ...view.look })
        setPanelMode(view.panels ?? false)
        setShifts(view.shifts ?? [])
        setWide(view.wide ?? 'whole')
        setStrip(view.strip)
      }
      setIndex(start.page ? Math.min(pages.length - 1, start.page - 1) : result.restore(pages, initial))
      setPaged(result)
    }).catch((e) => {
      if (!controller.signal.aborted) {
        setPassword(undefined)
        setError((e as Error).message)
      }
    })
    return () => {
      controller.abort()
      opened?.close()
    }
  }, [book.id, book.libraryId, book.series, pdf, initial, revision, start.page])

  useEffect(() => {
    if (!ready || !pages[index] || !paged) return
    progress.opened()
    progress.observe(paged.locator(pages[index], index, pageCount))
    if (seenIndex.current !== undefined && seenIndex.current !== index && index === pageCount - 1 &&
      !finishOffered.current && !offer) {
      finishOffered.current = true
      setFinish(true)
    }
    seenIndex.current = index
  }, [index, pageCount, pages, paged, progress, ready, offer])

  function scaleBy(multiplier: number, point: Point) {
    const element = viewport.current
    if (!element) return
    const current = zoomFactor.current
    const scale = Math.max(1, Math.min(4, Math.round(current * multiplier * 1000) / 1000))
    if (scale === current) return
    const ratio = scale / current
    const rect = element.getBoundingClientRect()
    const x = point.x - rect.left
    const y = point.y - rect.top
    // A pinch may move both pointers before React commits the new geometry.
    const pending = zoomAnchor.current
    const left = pending ? pending.scrollX - pending.x : element.scrollLeft
    const top = pending ? pending.scrollY - pending.y : element.scrollTop
    zoomAnchor.current = { x, y, scrollX: (left + x) * ratio, scrollY: (top + y) * ratio }
    zoomFactor.current = scale
    setZoom(scale)
    if (!pdf) saveView({ zoom: scale })
  }

  const zoomWheel = useEffectEvent((e: WheelEvent) => {
    if (!e.ctrlKey || !e.deltaY) return
    e.preventDefault()
    const delta = e.deltaMode === 1 ? e.deltaY * 16 : e.deltaY
    scaleBy(Math.exp(-delta / 220), { x: e.clientX, y: e.clientY })
  })

  useEffect(() => {
    const element = viewport.current
    if (!element) return
    const measure = () => setSize({ width: element.clientWidth, height: element.clientHeight })
    const wheel = (event: WheelEvent) => zoomWheel(event)
    const observer = new ResizeObserver(measure)
    observer.observe(element)
    measure()
    element.addEventListener('wheel', wheel, { passive: false })
    return () => {
      observer.disconnect()
      element.removeEventListener('wheel', wheel)
      if (scrollingFrame.current !== undefined) cancelAnimationFrame(scrollingFrame.current)
    }
  }, [])

  useLayoutEffect(() => {
    const anchor = zoomAnchor.current
    if (anchor) {
      viewport.current?.scrollTo({ left: anchor.scrollX - anchor.x, top: anchor.scrollY - anchor.y })
      zoomAnchor.current = undefined
    }
  }, [zoom])

  function scrollTo(index: number) {
    const element = scrollPages.current?.children.item(index) as HTMLElement | null
    if (!element || !viewport.current) return
    ignoreScroll.current = true
    viewport.current.scrollTo({ top: element.offsetTop })
    requestAnimationFrame(() => { ignoreScroll.current = false })
  }

  const positionVertical = useEffectEvent(() => {
    if (layout === 'scroll' && ready) scrollTo(index)
  })
  useEffect(() => { positionVertical() }, [layout, ready])

  function observeScroll() {
    if (layout !== 'scroll' || ignoreScroll.current || scrollingFrame.current !== undefined) return
    scrollingFrame.current = requestAnimationFrame(() => {
      scrollingFrame.current = undefined
      const viewportElement = viewport.current
      const children = scrollPages.current?.children
      if (!viewportElement || !children?.length) return
      if (viewportElement.scrollHeight - viewportElement.scrollTop - viewportElement.clientHeight < 3) {
        setIndex(children.length - 1)
        return
      }
      const at = viewportElement.scrollTop + viewportElement.clientHeight * 0.31
      let first = 0, last = children.length
      while (first + 1 < last) {
        const middle = (first + last) >> 1
        if ((children.item(middle) as HTMLElement).offsetTop > at) last = middle
        else first = middle
      }
      setIndex(first)
    })
  }

  /** Goes to a page that isn't the next one, keeping the way back (B4.1). */
  function jumpTo(next: number) {
    const target = Math.max(0, Math.min(pageCount - 1, next))
    if (!ready) return
    if (target !== index) back.left(index)
    moveTo(target)
  }
  const { arrived } = back
  useEffect(() => { arrived(index) }, [arrived, index])

  function moveTo(next: number, nextPart = 0) {
    if (!ready) return
    const target = Math.max(0, Math.min(pageCount - 1, next))
    setPart(nextPart)
    if (layout === 'scroll') scrollTo(target)
    else viewport.current?.scrollTo({ left: 0, top: 0 })
    setIndex(target)
  }

  /** Turns the page as the reader chose (B3.12). */
  function turn(step: number) {
    if (layout === 'scroll') flip(step)
    else turnPage(viewport.current, step > 0 !== rtl ? 1 : -1, () => latestFlip.current(step))
  }
  // Another turn may come before this one is made.
  const latestFlip = useRef(flip)
  useEffect(() => { latestFlip.current = flip })

  function flip(step: number) {
    // The halves of a split page come before the next page (B8.8).
    const within = part + step
    if (within >= 0 && within < parts.length) {
      setPart(within)
      viewport.current?.scrollTo({ left: 0, top: 0 })
      return
    }
    const target = comicTurnTarget(layout, groups, groupIndex, index, pageCount, step)
    if (target === index) return
    moveTo(target, step < 0 ? partsOf(target).length - 1 : 0)
  }

  // A tap or click at the side of the page turns it (mirrored for right-to-left books), as in
  // other comic readers. Not while zoomed in, where a drag pans, nor in the scrolled layout.
  // Any other tap shows or hides the controls, as in the app.
  function tapTurn(event: MouseEvent<HTMLDivElement>) {
    if (loupeTouched.current) {
      loupeTouched.current = false
      return
    }
    if (pdf && event.button === 0 && highlights.tap(event)) return
    if (event.button !== 0) return
    if (pdf && ((mouse.current && (event.target as Element).closest('[data-pdf-text]')) || window.getSelection()?.isCollapsed === false)) return
    const page = (event.currentTarget.closest('[data-reader-surface]') ?? event.currentTarget).getBoundingClientRect()
    const zone = canPan ? 'controls' : tapZone(event.clientX - page.left, page.width, rtl)
    if (zone !== 'controls') turn(zone === 'forward' ? 1 : -1)
    else if (!mouse.current) toggleControls.current?.()
  }

  function touchStart(event: PointerEvent<HTMLDivElement>) {
    mouse.current = event.pointerType === 'mouse'
    if (magnifier && !pdf && event.pointerType !== 'mouse') {
      // With the magnifier on, a finger moves the loupe rather than the page.
      event.currentTarget.setPointerCapture(event.pointerId)
      loupeTouched.current = true
      setLoupe(loupeAt(event.clientX, event.clientY, event.pointerType === 'touch'))
      return
    }
    if (event.pointerType === 'mouse' && (!canPan || event.button !== 0)) return
    if ((event.target as Element).closest('[data-pdf-text]') && pointers.current.size === 0 && event.pointerType === 'mouse') return
    pointers.current.set(event.pointerId, { x: event.clientX, y: event.clientY })
    if (layout !== 'scroll' || zoom > 1) event.currentTarget.setPointerCapture(event.pointerId)
  }

  function touchMove(event: PointerEvent<HTMLDivElement>) {
    if (magnifier && !pdf && (event.pointerType === 'mouse' || loupeTouched.current)) {
      setLoupe(loupeAt(event.clientX, event.clientY, event.pointerType === 'touch'))
      if (event.pointerType !== 'mouse') return
    }
    const previous = pointers.current.get(event.pointerId)
    if (!previous) return
    const point = { x: event.clientX, y: event.clientY }
    const other = [...pointers.current.entries()].find(([id]) => id !== event.pointerId)?.[1]
    if (other) {
      const before = distance(previous, other)
      if (before > 0) scaleBy(distance(point, other) / before, {
        x: (point.x + other.x) / 2,
        y: (point.y + other.y) / 2,
      })
    } else if (canPan && viewport.current && (layout !== 'scroll' || event.pointerType === 'mouse')) {
      viewport.current.scrollBy({ left: previous.x - point.x, top: previous.y - point.y })
    }
    pointers.current.set(event.pointerId, point)
  }

  function endTouch(event: PointerEvent<HTMLDivElement>) {
    if (event.pointerType !== 'mouse' && loupeTouched.current) setLoupe(undefined)
    pointers.current.delete(event.pointerId)
  }

  function resetZoom() {
    zoomFactor.current = 1
    zoomAnchor.current = undefined
    setZoom(1)
    if (!pdf) saveView({ zoom: 1 })
  }

  function stepZoom(step: 1 | -1) {
    const box = viewport.current?.getBoundingClientRect()
    if (!box) return
    const current = zoomFactor.current
    scaleBy(zoomStep(current, step) / current, { x: box.left + box.width / 2, y: box.top + box.height / 2 })
  }

  function setMode(value: ComicLayout) {
    resetZoom()
    setLayout(value)
    viewport.current?.scrollTo({ left: 0, top: 0 })
    if (!pdf) saveView({ layout: value, zoom: 1 })
    else try { localStorage.setItem(`monterrey.comic.layout.${book.id}`, value) } catch { /* optional storage */ }
  }

  function fit(page: ComicPage, count: number) {
    return comicWidth(page, count, size.width, size.height, fitMode, zoom)
  }
  // A webtoon's strip, or one sized by hand, takes a share of the width (B8.2).
  const scrollBase = webtoon || strip ? size.width * stripWidth(strip, landscape) / 100 : Math.min(size.width, 1040)
  const scrollFit = (page: ComicPage) => fitMode === 'page' ? scrollBase * zoom : comicWidth(page, 1, size.width, size.height, fitMode, zoom)
  const scrollWidth = layout === 'scroll' && fitMode !== 'page' ? Math.max(scrollBase, ...pages.map(scrollFit)) : scrollBase * zoom

  const prefetch = useEffectEvent(() => {
    if (!ready || !paged) return
    const active = new Set(visible)
    for (let next = Math.max(0, index - 2); next <= Math.min(pageCount - 1, index + 4); next++) {
      if (layout !== 'scroll' && active.has(next)) continue
      const page = pages[next]
      const width = layout === 'scroll' ? scrollFit(page) : fit(page, groups.find((group) => group.includes(next))?.length ?? 1)
      paged.prefetch(page, width)
    }
  })
  useEffect(() => { prefetch() }, [index, layout, size, zoom, manifest, fitMode, geometry])

  async function openSibling(direction: 'previous' | 'next') {
    setChangingComic(true)
    setComicError('')
    try {
      const { id } = await api<{ id: string }>('POST', `/api/local/comics/${encodeURIComponent(book.id)}/siblings`, { direction })
      await settingsWriter.flush()
      progress.flush()
      history.pushState(null, '', `/read/${encodeURIComponent(id)}`)
      dispatchEvent(new PopStateEvent('popstate'))
    } catch (error) {
      setComicError((error as Error).message)
      setChangingComic(false)
    }
  }

  /** Downloads a streamed comic, then reads on in the copy on this computer. */
  async function keep() {
    if (keeping) return
    setKeeping(true)
    setComicError('')
    try {
      await settingsWriter.flush()
      await progress.sent()
      const { id } = await api<{ id: string }>('POST', `/api/local/streams/${encodeURIComponent(book.id)}/keep`)
      history.replaceState(null, '', readerHref(id))
      dispatchEvent(new PopStateEvent('popstate'))
    } catch (error) {
      setComicError((error as Error).message)
      setKeeping(false)
    }
  }

  /** Kavita isn't told where you are unless you ask (B13.8). */
  async function sendPlace() {
    if (placing === 'sending') return
    setPlacing('sending')
    setComicError('')
    try {
      await progress.sent()
      await api('POST', `/api/local/kavita-place/${encodeURIComponent(book.id)}`)
      setPlacing('sent')
      setTimeout(() => setPlacing(undefined), 3000)
    } catch (error) {
      setComicError((error as Error).message)
      setPlacing(undefined)
    }
  }

  async function markFinished() {
    try {
      await api('PUT', `${bookPath(book.id)}/state`, { status: 'finished' })
      progress.flush()
      setFinish(false)
      setFinishError('')
      return true
    } catch (e) {
      setFinishError((e as Error).message)
      return false
    }
  }

  async function retryReading() {
    if (pdf && book.desktop?.local) {
      try {
        const { id } = await retryLocalPdf(book.id)
        location.replace(`/read/${encodeURIComponent(id)}${location.search}`)
      } catch (e) {
        setError((e as Error).message)
      }
      return
    }
    setError('')
    setRevision((n) => n + 1)
  }

  const [searchRequest, setSearchRequest] = useState(0)
  const highlights = usePdfHighlights({
    book: pdf ? book : undefined, highlights: kept, focused: focusedQuote, dark: darkPages, viewport, wordLookup,
    search: (text) => { setPdfQuery(text); setSearchRequest((n) => n + 1) },
  })

  // A comic's chapters (B8.12): ComicInfo's bookmarks or the archive's folders.
  const comicChapters = useMemo(() => pdf ? [] : (book.contents ?? []).map((chapter) =>
    ({ id: chapter.href, title: chapter.title, page: chapter.startPosition, children: [] })), [pdf, book.contents])
  const chapterOutline = useMemo(() => comicChapters.length ? async () => comicChapters : undefined, [comicChapters])
  const outline = paged?.outline ?? chapterOutline
  // A scan's text is the server's to know; the desktop's own files stay with the desktop.
  const { recognition, act: recognise, failed: recognitionFailed } = useRecognition(pdf && !desktop ? book.id : undefined)
  const recognised = (recognition?.found ?? 0) > 0
  const find = useMemo(() => recognised ? serverFinder(bookPath(book.id)) : paged?.find, [recognised, paged, book.id])
  const fileText = paged?.pageText
  // Asked again when a page is read while it shows.
  const readUpTo = recognition?.found
  const [pageHasText, setPageHasText] = useState(true)
  const pageText = useMemo(() => fileText && (async (page: number): Promise<PdfPageWords> => {
    const own = await fileText(page)
    const scan = !own.trim() && readUpTo
      ? await api<{ text: string; source: string }>('GET', `${bookPath(book.id)}/text/${page}`) : undefined
    setPageHasText(!!own.trim())
    return { text: scan?.text ?? own, recognised: scan?.source === 'recognised' }
  }), [fileText, readUpTo, book.id])
  const labels = pageLabels(book.pageLabels ?? paged?.pageLabels, pageCount)
  const markedOn = (page: number) => spoken?.page === page ? spoken : pdfMatch?.page === page ? pdfMatch : undefined
  const pageRuns = paged?.pageRuns
  const aloudPages: PdfPages = {
    language: book.language, total: pageCount,
    here: () => (visible[0] ?? index) + 1,
    text: async (page) => {
      const own = await pageRuns!(page)
      if (own.value.trim() || !readUpTo) return own
      // A scan's page: the words the server read on it, which it can't point to.
      const { text } = await api<{ text: string }>('GET', `${bookPath(book.id)}/text/${page}`)
      return { value: text, runs: [] }
    },
    show: (said) => {
      setSpoken(said?.hit)
      if (said && !visible.includes(said.page - 1)) moveTo(said.page - 1)
    },
    chapter: (page) => book.contents?.findLast((chapter) => chapter.startPosition > 0 && chapter.startPosition <= page)?.href,
  }
  const latestAloud = useRef(aloudPages)
  useEffect(() => { latestAloud.current = aloudPages })
  const aloud = useReadAloud(ready && pageRuns ? () => {
    const now = () => latestAloud.current
    return Promise.resolve(pdfSource({
      language: now().language, total: now().total, here: () => now().here(), text: (page) => now().text(page),
      show: (said) => now().show(said), chapter: (page) => now().chapter(page),
    }))
  } : undefined)
  const locatorAt = (page: number) => paged && pages[page - 1] ? paged.locator(pages[page - 1], page - 1, pageCount) : undefined
  const notesBook = { ...book, contents: book.contents ?? [], pageCount, pageLabels: labels, highlights: kept.live, marks: marks.records }
  return <PdfMarks.Provider value={highlights.marks}><ReaderShell toggleControls={toggleControls} title={book.title} back={props.back} backLabel={book.stream?.name} rememberKey={book.id} aloud={aloud}
    bookSidebar={desktop && !book.stream ? {
      syncs: syncsWith(book),
      printed: (page) => labels[page - 1],
      thumbnail: ready && paged && !needGeometry ? (number) => {
        const page = pages[number - 1]
        return page ? paged.preview(page) : null
      } : undefined,
      quotesAvailable: pdf, quotes: quotes.items, quoteError: quotes.error, quoteSaved: quotes.saved, removing: quotes.removing,
      removeQuote: (quote) => void quotes.remove(quote),
      openQuote: (quote) => {
        setFocusedQuote(quote.id)
        jumpTo((placeOf(quote).locations?.position ?? 1) - 1)
      },
      notes: {
        state: bookNotes, book: notesBook,
        pageTarget: (page) => ({ kind: 'page', page, locator: locatorAt(page) }),
        go: ({ id, target }) => {
          setPdfMatch(undefined)
          setFocusedQuote(target.kind === 'text' ? id : undefined)
          jumpTo((notePage(target) ?? 1) - 1)
        },
      },
    } : undefined}
    page={index + 1} total={pageCount} ready={ready} rtl={rtl}
    openNotes={pdf && start.notes} notes={(close) => <NotesPanel book={notesBook}
      go={(record) => {
        const at = highlightPage(record.value.locator)
        if (at > 0) jumpTo(at - 1)
        close()
      }}
      jump={(locator) => { jumpTo((locator.locations?.position ?? 1) - 1); close() }} edit={highlights.edit} />}
    searchRequest={searchRequest}
    selectPassage={ready ? highlights.selectPassage : undefined} selection={ready ? highlights.selectButton : undefined}
    contentsPanel={ready && outline ? (close) => <PdfContents outline={outline} page={index + 1}
      total={pageCount} label={(page) => labels[page - 1] ?? page} jump={(page) => { jumpTo(page - 1); close() }} /> : undefined}
    pageText={ready && pageText ? <PdfPageText key={index} page={index + 1} total={pageCount}
      seek={(page) => jumpTo(page - 1)} read={pageText} reading={props.reading} typography={props.typography}
      scan={recognition && <RecognitionControls recognition={recognition} act={(...change) => void recognise(...change)}
        failed={recognitionFailed} isAdmin={props.isAdmin} pageHasText={pageHasText} />} /> : undefined}
    search={ready && find ? (close) => <PdfSearch find={find} query={pdfQuery} setQuery={setPdfQuery} visit={(hit) => {
      setPdfMatch(hit)
      jumpTo(hit.page - 1)
      close()
      requestAnimationFrame(() => viewport.current?.focus({ preventScroll: true }))
    }} /> : undefined}
    wheelTurns={!canPan} turn={turn} seek={(page) => jumpTo(page - 1)}
    extraControls={!pdf && ready && <>
      <button className={styles.control} type="button" ref={thumbnailsButton} aria-expanded={thumbnails}
        onClick={() => setThumbnails(true)}>Thumbnails</button>
      {book.stream?.canKeep && <button className={styles.control} type="button" aria-disabled={keeping}
        onClick={() => { void keep() }}>{keeping ? 'Downloading…' : 'Download to keep'}</button>}
      {book.stream?.kavita && <button className={styles.control} type="button" aria-disabled={placing === 'sending'}
        onClick={() => { void sendPlace() }}>{placing === 'sending' ? 'Sending…' : placing === 'sent' ? 'Place sent' : 'Send place to Kavita'}</button>}
      {(['previous', 'next'] as const).map((side) => siblings?.[side] && <button key={side} type="button"
        className={styles.control} disabled={changingComic} title={siblings[side]}
        onClick={() => { void openSibling(side) }}>{side === 'previous' ? 'Previous comic' : 'Next comic'}</button>)}
    </>}
    pageZoom={(step) => { if (step === 0) resetZoom(); else stepZoom(step) }}
    marks={book.stream ? undefined : {
      state: marks, here: marks.marks?.filter((mark) => markShown({ positions: visible.map((i) => i + 1) }, mark.locator)) ?? [],
      place: (locator) => markPlace(locator, book.contents ?? [], labels),
      current: paged && ready ? () => paged.locator(pages[index], index, pageCount) : undefined,
      jump: (locator) => {
        if (!paged || !ready) return false
        jumpTo(paged.restore(pages, locator))
        if (offer) resolve(false)
        return true
      },
    }}
    jumpBack={ready && back.target !== undefined ? {
      label: `Back to page ${labels[back.target] ?? back.target + 1}`,
      go: () => {
        const target = back.target
        back.taken()
        if (target !== undefined) moveTo(target)
      },
    } : undefined}
    printedAt={(page) => labels[page - 1]} goTo={labels.length ? { labels, go: jumpTo } : undefined}
    place={placeBook(book, pageCount)} progress={pageCount ? (index + 1) / pageCount : 0}
    palette={palette} warmth={warmthTint(props.reading.warmth)}
    announcement={pdfMatch?.page === index + 1 ? `Match on page ${pdfMatch.page}. ${pdfMatch.text}`
      : ready && offer ? resumePrompt(offer) : finish ? finishPrompt : undefined}
    seekPreview={(page) => pages[page - 1] && paged?.preview(pages[page - 1])}
    settings={<ReadingSettingsPanel settings={props.chosenReading} update={props.setReading} appDark={props.appDark} type={false}
      formatNote={desktop ? presentationCapabilities[pdf ? 'pdf' : 'comic'].note : undefined}
      typography={pdf && props.typography ? { ...props.typography, transcript: true } : undefined}
      managed={props.typography?.managed} applyPreset={props.applyReadingPreset}
      pageScope={props.pageThemeScope} bookOnly={props.bookOnly}
      reset={props.resetReading} isDefault={props.readingIsDefault} chosen={props.readingChosen}>
      <label className={styles.option}>{pdf ? 'Page layout' : 'Comic layout'}
        <select value={chosenLayout} onChange={(e) => setMode(e.target.value as ComicLayout)}>
          <option value="auto">Auto</option>
          <option value="single">Single page</option>
          <option value="spread">Two pages</option>
          <option value="scroll">Vertical scroll</option>
        </select>
      </label>
      {!pdf &&
        <label className={styles.option}>Reading direction
          <select value={direction} onChange={(event) => changeDirection(event.target.value as ComicView['direction'])}>
            <option value="book">From the comic</option><option value="ltr">Left to right</option><option value="rtl">Right to left</option>
          </select>
        </label>}
      {upscale.settings}
      {!pdf && layout === 'scroll' && <label className={styles.option}>Strip width
        <select data-setting="comic-strip" value={stripWidth(strip, landscape)} onChange={(event) => {
          const value = Number(event.target.value) as StripWidth
          setStrip(value)
          saveView({ strip: value })
        }}>
          <option value="60">60%</option><option value="75">75%</option><option value="100">All</option>
        </select>
      </label>}
      {pdf && paged?.findCrop && ready && <PdfCropControls saved={crop} page={index + 1} pageCount={pageCount}
        change={(next) => { setCrop(next); saveCrop(book.id, next) }}
        find={() => paged.findCrop!(new AbortController().signal)}
        picture={(number, width) => measuredPages[number - 1] && paged.preview(measuredPages[number - 1], width)} />}
      {pdf && <label className={styles.check}>
        <input type="checkbox" data-setting="pdf-dark" checked={props.reading.darkPdf}
          onChange={(event) => props.setReading({ darkPdf: event.target.checked })} /> Dark pages when the page colour is
        dark: figures keep their hues
      </label>}
      {(!pdf || desktop) && <label className={styles.option}>Page fit
        <select data-setting="page-fit" value={fitMode} onChange={(event) => {
          const value = event.target.value as ComicFit
          setFitMode(value)
          if (!pdf) saveView({ fit: value })
          else {
            resetZoom()
            viewport.current?.scrollTo({ left: 0, top: 0 })
            try { localStorage.setItem(`monterrey.pdf.fit.${book.id}`, value) } catch { /* optional device storage */ }
          }
        }}>
          <option value="page">Whole page</option><option value="width">Fit width</option>
          <option value="height">Fit height</option>{!pdf && <option value="original">Original size</option>}
        </select>
      </label>}
      {!pdf && <label className={styles.option}>Background
        <select data-setting="comic-background" value={background} onChange={(event) => {
          const value = event.target.value as ComicBackground
          setBackground(value)
          saveView({ background: value })
        }}>
          <option value="theme">Reading theme</option><option value="black">Black</option>
          <option value="white">White</option><option value="paper">Paper</option>
          <option value="edge">Match the page edge</option>
        </select>
      </label>}
      {!pdf && <label className={styles.check}>
        <input type="checkbox" data-setting="comic-trim" checked={trim} onChange={(event) => {
          setTrim(event.target.checked)
          saveView({ trim: event.target.checked })
        }} /> Trim white and black borders
      </label>}
      {!pdf && layout !== 'scroll' && <label className={styles.check}>
        <input type="checkbox" data-setting="comic-panels" checked={panelMode} onChange={(event) => {
          setPanelMode(event.target.checked)
          setPart(0)
          saveView({ panels: event.target.checked })
        }} /> Panel by panel: each tap moves to the next panel
      </label>}
      {!pdf && <label className={styles.check}>
        <input type="checkbox" data-setting="comic-magnifier" checked={magnifier} onChange={(event) => {
          setMagnifier(event.target.checked)
          setLoupe(undefined)
          try { localStorage.setItem(magnifierKey, event.target.checked ? '1' : '0') } catch { /* this visit only */ }
        }} /> Magnifier: follows the pointer, or your finger while it’s on
      </label>}
      {!pdf && <fieldset className={styles.option} data-setting="comic-look">
        <legend>Picture</legend>
        {(['brightness', 'contrast'] as const).map((key) => <label key={key} className={styles.option}>
          {key === 'brightness' ? 'Brightness' : 'Contrast'}
          <input type="range" min={-50} max={50} step={5} value={look[key]} data-setting={`comic-${key}`}
            aria-valuetext={`${look[key] > 0 ? '+' : ''}${look[key]}%`} onChange={(event) => {
              const next = { ...look, [key]: Number(event.target.value) }
              setLook(next)
              saveView({ look: next })
            }} />
        </label>)}
        <label className={styles.option}>Sharpness
          <select data-setting="comic-sharpness" value={look.sharpness} onChange={(event) => {
            const next = { ...look, sharpness: Number(event.target.value) }
            setLook(next)
            saveView({ look: next })
          }}>
            <option value={0}>Off</option><option value={1}>Light</option>
            <option value={2}>Medium</option><option value={3}>Strong</option>
          </select>
        </label>
        <label className={styles.check}>
          <input type="checkbox" data-setting="comic-greyscale" checked={look.greyscale} onChange={(event) => {
            const next = { ...look, greyscale: event.target.checked }
            setLook(next)
            saveView({ look: next })
          }} /> Greyscale
        </label>
        <button type="button" className={styles.control} disabled={!lookFilter(look)} onClick={() => {
          setLook(plainLook)
          saveView({ look: plainLook })
        }}>Reset picture</button>
      </fieldset>}
      {!pdf && <label className={styles.option}>Wide pages
        <select data-setting="comic-wide" value={wide} onChange={(event) => {
          const value = event.target.value as WidePages
          setWide(value)
          setPart(0)
          saveView({ wide: value })
        }}>
          <option value="whole">Whole</option><option value="split">Split in two</option>
          <option value="rotate">Turn sideways</option>
        </select>
      </label>}
      {!pdf && (pairs || shifts.length > 0) && <div className={styles.option}>
        <span>{shifts.includes(visible[0]) ? 'Pairs shifted from here' : 'Pages out of step?'}</span>
        <button type="button" className={styles.control} data-setting="comic-shift" disabled={!pairs || !visible.length}
          onClick={() => {
            const next = shiftAt(shifts, visible[0])
            setShifts(next)
            saveView({ shifts: next })
          }}>{shifts.includes(visible[0]) ? 'Undo the shift' : 'Shift by one page'}</button>
      </div>}
      <div className={styles.option}>
        <span>Zoom · {Math.round(zoom * 100)}%</span>
        <span className={styles.zoomButtons}>
          <button type="button" className={styles.control} aria-label="Zoom out" disabled={zoom <= 1} onClick={() => stepZoom(-1)}>−</button>
          <button type="button" className={styles.control} aria-label="Zoom in" disabled={zoom >= 4} onClick={() => stepZoom(1)}>+</button>
          <button type="button" className={styles.control} disabled={zoom === 1} onClick={resetZoom}>Reset zoom</button>
        </span>
      </div>
      <ReadingAidControls ruler={false} scrolls={layout === 'scroll'} />
    </ReadingSettingsPanel>}
    autoScroll={layout === 'scroll' && aids.scroll ? <AutoScroll target={() => viewport.current} /> : undefined}
    notice={ready && offer ? <ResumeNotice offer={offer} jump={() => {
      moveTo(paged?.restore(pages, offer.locator) ?? 0)
      resolve(true)
    }} stay={() => resolve(false)} /> : finish ? <FinishNotice bookId={book.id} finish={markFinished}
      later={() => setFinish(false)} error={finishError} /> : undefined}
  >
    <div className={styles.comicViewport} ref={viewport} onScroll={observeScroll}
      role="region" aria-label={pdf ? 'PDF pages' : 'Comic pages'} tabIndex={ready ? 0 : undefined}
      data-reader-pan={canPan ? '' : undefined}
      data-zoom={zoom.toFixed(2)} data-layout={layout} data-fit={fitMode} data-direction={rtl ? 'rtl' : 'ltr'}
      data-background={pdf ? undefined : background} data-trim={trim || undefined}
      data-look={pdf ? undefined : lookFilter(look)} data-pdf-dark={darkPages || undefined}
      style={{ touchAction: layout === 'scroll' || pdf ? 'pan-y' : 'none', background: viewBackground,
        ...(!pdf && lookFilter(look) ? { '--comic-filter': lookFilter(look) } : {}) } as CSSProperties}
      onClick={tapTurn}
      onContextMenu={pdf && desktop ? (event) => {
        if (!(event.target instanceof Element)) return
        const text = event.target.closest('[data-pdf-text]')
        if (text) wordLookup.context(event.nativeEvent, text, (range) => {
          const locator = pdfHighlightAt(text, range, pageCount)
          if (locator) return {
            quote: () => { void quotes.add(locator).then((ok) => { if (ok) document.getSelection()?.removeAllRanges() }) },
            note: () => {
              bookNotes.begin({ kind: 'text', text: locator.text.highlight, locator }, true)
              document.getSelection()?.removeAllRanges()
            },
          }
        })
      } : undefined}
      onDoubleClick={pdf && desktop ? (event) => {
        if (!(event.target instanceof Element)) return
        const text = event.target.closest('[data-pdf-text]')
        if (text) wordLookup.double(event.nativeEvent, text)
      } : undefined}
      onPointerDown={touchStart} onPointerMove={touchMove} onPointerUp={endTouch} onPointerCancel={endTouch}
      onLostPointerCapture={endTouch} onPointerLeave={() => setLoupe(undefined)}>
      {loupe && <div className={styles.loupe} data-loupe="" aria-hidden="true" style={{
        left: loupe.x - loupeSize / 2, top: loupe.y - loupeSize / 2 - (loupe.above ? loupeSize * 0.7 : 0),
        width: loupeSize, height: loupeSize, backgroundImage: `url("${loupe.src}")`,
        backgroundSize: loupe.backgroundSize, backgroundPosition: loupe.backgroundPosition,
      }} />}
      {darkPages && <svg className={styles.filters} aria-hidden="true">
        <filter id="pdf-dark" colorInterpolationFilters="sRGB">
          <feColorMatrix type="matrix" values={darkPdfColours(palette.bg, palette.ink).map((v) => v.toFixed(5)).join(' ')} />
        </filter>
      </svg>}
      {!pdf && look.sharpness > 0 && <svg className={styles.filters} aria-hidden="true">
        <filter id={`comic-sharpen-${look.sharpness}`} colorInterpolationFilters="sRGB">
          <feConvolveMatrix order="3" kernelMatrix={sharpenKernel(look.sharpness)} preserveAlpha="true" />
        </filter>
      </svg>}
      {ready && (layout === 'scroll' ? <div className={styles.comicScroll} ref={scrollPages} style={{ width: scrollWidth }}>
        {pages.map((page, i) => <Fragment key={page.index}>
          {paged?.renderPage(page, scrollFit(page), Math.abs(i - index) > 2, markedOn(i + 1),
            i === index ? upscale.url : undefined)}
        </Fragment>)}
      </div> : <div className={styles.comicStage} data-paired={visible.length === 2 || undefined}
        data-part={shownPart === 'whole' ? undefined : typeof shownPart === 'string' ? shownPart : 'panel'}
        data-panel={typeof shownPart === 'string' ? undefined : `${Math.min(part, parts.length - 1) + 1} of ${parts.length}`}>
        {displayOrder(visible, rtl).map((number) => <Fragment key={number}>
          {paged?.renderPage(shown(number), fit(shown(number), visible.length), false,
            markedOn(number + 1), number === index ? upscale.url : undefined)}
        </Fragment>)}
      </div>)}
    </div>
    {upscale.dialog}
    {highlights.overlay}
    {pdf && wordLookup.overlay}
    {comicError && <p className={styles.readerNotice} role="alert">{comicError}</p>}
    {thumbnails && paged && <ComicThumbnails pages={pages} index={index} jump={jumpTo} preview={(page) =>
      !needGeometry || geometry[page.index] ? paged.preview(page) : <span>Not ready</span>}
      close={() => { setThumbnails(false); requestAnimationFrame(() => thumbnailsButton.current?.focus()) }} />}
    {error && <div className={styles.readerError} role="alert">
      <p>{error}</p>
      <button type="button" className={styles.control} onClick={() => { void retryReading() }}>Retry</button>
      {pdf && book.desktop?.local && <a className={styles.control} href="/">Back to library</a>}
    </div>}
    {password && <PdfPasswordDialog key={password.attempt} {...password} />}
    {passwordCancelled && <div className={styles.readerError}>
      <p>This PDF is locked.</p>
      <button className={styles.control} type="button" onClick={() => {
        setPasswordCancelled(false)
        setRevision((value) => value + 1)
      }}>Enter password</button>
    </div>}
  </ReaderShell></PdfMarks.Provider>
}
