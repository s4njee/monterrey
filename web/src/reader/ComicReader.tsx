import { Fragment, useEffect, useEffectEvent, useLayoutEffect, useMemo, useRef, useState, type MouseEvent, type PointerEvent } from 'react'
import { desktop, onCommand } from '../platform'
import { api, bookPath, errorMessage } from '../api'
import { comicGroups, comicImageURL, comicLocator, comicTurnTarget, comicWidth, pageAspect, restoreComic, type ComicFit, type ComicLayout, type ComicManifest, type ComicPage, type ComicView } from './comicPages'
import type { PagedBook } from './pagedBook'
import { retryLocalPdf } from '../desktopPdfIndex'
import { comicPairs, displayOrder, SPREAD_QUERY } from './spreads'
import { useMedia } from './useMedia'
import { ReaderShell } from './ReaderShell'
import { tapSide } from './swipe'
import { FinishNotice, ResumeNotice, finishPrompt, resumePrompt } from './ReaderOptions'
import { zoomStep } from './fixedLayout'
import { ReadingSettingsPanel } from './ReadingSettingsPanel'
import { LocalCbrPage } from './LocalCbrPage'
import { ComicPageImage } from './ComicPageImage'
import { UpscaledComicImage, useMangaUpscale } from './mangaUpscale'
import { ComicThumbnails } from './ComicThumbnails'
import { comicViewWriter, loadComicView } from './comicView'
import { PdfContents } from './PdfContents'
import { PdfSearch } from './PdfSearch'
import { PdfPasswordDialog } from './PdfPasswordDialog'
import { PdfPageText } from './PdfPageText'
import { presentationCapabilities } from './typography'
import type { PdfHit } from './pdfText'
import { useWordLookup } from './useWordLookup'
import { useQuotes } from './useQuotes'
import { useBookNotes } from './useBookNotes'
import { PdfQuotes, pdfQuoteAt } from './pdfQuotes'
import type { Quote } from './quotes'
import { pagePalette, warmthTint } from './readingSettings'
import type { BookReaderView } from './types'
import styles from './reader.module.css'

type Point = { x: number; y: number }
const distance = (a: Point, b: Point) => Math.hypot(a.x - b.x, a.y - b.y)

function ComicImage({ page, width, lazy, enhanced }: { page: ComicPage; width: number; lazy: boolean; enhanced?: string }) {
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
      <p role="alert">{reason?.url === url ? reason.message : `Could not display this ${page.href?.split('.').at(-1)?.toUpperCase() ?? 'image'} page.`}</p>
      <button className={styles.control} type="button" onClick={() => setRetry((n) => n + 1)}>Retry page {page.index + 1}</button>
    </div> : <>
      <ComicPageImage url={url} href={page.href} alt={`Comic page ${page.index + 1}`} lazy={lazy} onError={() => setFailure(url)} />
      <UpscaledComicImage url={enhanced} />
    </>}
  </div>
}

async function openComic(id: string, signal: AbortSignal): Promise<PagedBook> {
  const manifest = await api<ComicManifest>('GET', `${bookPath(id)}/pages`, undefined, { signal })
  const cbr = desktop && manifest.localCbr
  const preview = (page: ComicPage) => <ComicPageImage url={comicImageURL(page, 160, 1)}
    href={page.href} alt="" lazy={false} onError={() => undefined} />
  return {
    manifest,
    renderPage: (page, width, lazy, _match, enhanced) => cbr
      ? <LocalCbrPage id={id} page={page} width={width} lazy={lazy} format={manifest.comicSource} enhanced={enhanced} />
      : <ComicImage page={page} width={width} lazy={lazy} enhanced={enhanced} />,
    preview,
    prefetch: (page, width) => {
      if (cbr || /\.avif$/i.test(page.href ?? '')) return // Do not start full AVIF decodes ahead of the reader.
      const image = new Image()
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
  const wordLookup = useWordLookup()
  const quotes = useQuotes(pdf ? book.id : undefined)
  const bookNotes = useBookNotes(book.id)
  const [focusedQuote, setFocusedQuote] = useState<string>()
  const pdfQuotes = useMemo(() => {
    const pages = new Map<number, Quote[]>()
    for (const quote of quotes.items ?? []) {
      if (quote.anchor.format !== 'pdf') continue
      const matches = pages.get(quote.anchor.page) ?? []
      matches.push(quote)
      pages.set(quote.anchor.page, matches)
    }
    return { pages, focused: focusedQuote }
  }, [quotes.items, focusedQuote])
  const viewport = useRef<HTMLDivElement>(null)
  const scrollPages = useRef<HTMLDivElement>(null)
  const [paged, setPaged] = useState<PagedBook>()
  const [pdfQuery, setPdfQuery] = useState('')
  const [pdfMatch, setPdfMatch] = useState<PdfHit>()
  const [password, setPassword] = useState<{ attempt: number; incorrect: boolean; submit: (value: string) => void; cancel: () => void }>()
  const [passwordCancelled, setPasswordCancelled] = useState(false)
  const manifest = paged?.manifest
  const [error, setError] = useState('')
  const [revision, setRevision] = useState(0)
  const [index, setIndex] = useState(0)
  const [layout, setLayout] = useState<ComicLayout>(() => pdf ? savedLayout(book.id) : 'auto')
  const [direction, setDirection] = useState<ComicView['direction']>('book')
  const [fitMode, setFitMode] = useState<ComicFit>(() => {
    if (pdf && desktop) try {
      const value = localStorage.getItem(`monterrey.pdf.fit.${book.id}`)
      if (value === 'width' || value === 'height') return value
    } catch { /* optional device storage */ }
    return 'page'
  })
  const [zoom, setZoom] = useState(1)
  const [comicError, setComicError] = useState('')
  const [geometry, setGeometry] = useState<([number, number] | null)[]>([])
  const [siblings, setSiblings] = useState<{ previous?: string; next?: string }>()
  const [changingComic, setChangingComic] = useState(false)
  const [thumbnails, setThumbnails] = useState(false)
  const thumbnailsButton = useRef<HTMLButtonElement>(null)
  const settingsWriter = useMemo(() => comicViewWriter(book.id, setComicError), [book.id])
  const [size, setSize] = useState({ width: 0, height: 0 })
  const [finish, setFinish] = useState(false)
  const [finishError, setFinishError] = useState('')
  const seenIndex = useRef<number | undefined>(undefined)
  const finishOffered = useRef(false)
  const pointers = useRef(new Map<number, Point>())
  const zoomFactor = useRef(1)
  const zoomAnchor = useRef<{ x: number; y: number; scrollX: number; scrollY: number } | undefined>(undefined)
  const scrollingFrame = useRef<number | undefined>(undefined)
  const ignoreScroll = useRef(false)
  const pages = useMemo(() => manifest?.pages.map((page) => {
    const measured = geometry[page.index]
    return measured ? { ...page, width: measured[0], height: measured[1], spread: measured[0] > measured[1] } : page
  }) ?? [], [manifest, geometry])
  const rtl = direction === 'book' ? manifest?.readingDirection === 'rtl' : direction === 'rtl'
  const landscape = useMedia(SPREAD_QUERY)
  const pairs = comicPairs(layout, landscape, size.width)
  const needGeometry = !!manifest?.localCbr
  const groups = useMemo(() => comicGroups(pages, pairs, needGeometry), [pages, pairs, needGeometry])
  const groupIndex = groups.findIndex((group) => group.includes(index))
  const visible = groups[groupIndex] ?? []
  const pageCount = pages.length
  const ready = Boolean(pageCount && size.width)
  const forward = comicTurnTarget(layout, groups, groupIndex, index, pageCount, 1)
  const upscale = useMangaUpscale(desktop && book.desktop?.local && !pdf ? book.id : undefined,
    index, forward === index ? undefined : forward, ready, viewport)
  const canPan = zoom > 1 || fitMode !== 'page' || layout === 'scroll'

  function changeDirection(next: ComicView['direction']) {
    setDirection(next)
    settingsWriter.update({ layout, direction: next, fit: fitMode, zoom })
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
    const preferences = pdf ? undefined : loadComicView(book.id, controller.signal)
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
  }, [book.id, pdf, initial, revision, start.page])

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
    if (!pdf) settingsWriter.update({ layout, direction, fit: fitMode, zoom: scale })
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

  function moveTo(next: number) {
    if (!ready) return
    const target = Math.max(0, Math.min(pageCount - 1, next))
    if (layout === 'scroll') scrollTo(target)
    else viewport.current?.scrollTo({ left: 0, top: 0 })
    setIndex(target)
  }

  function turn(step: number) {
    moveTo(comicTurnTarget(layout, groups, groupIndex, index, pageCount, step))
  }

  // A tap or click on the left or right third of the page turns it (mirrored for
  // right-to-left books), as in other comic readers. Not while zoomed in, where a
  // drag pans, nor in the scrolled layout.
  function tapTurn(event: MouseEvent<HTMLDivElement>) {
    if (canPan || event.button !== 0) return
    if (pdf && ((event.target as Element).closest('[data-pdf-text]') || window.getSelection()?.isCollapsed === false)) return
    const rect = event.currentTarget.getBoundingClientRect()
    const side = tapSide((event.clientX - rect.left) / rect.width)
    if (side) turn(rtl ? -side : side)
  }

  function touchStart(event: PointerEvent<HTMLDivElement>) {
    if (event.pointerType === 'mouse' && (!canPan || event.button !== 0)) return
    if ((event.target as Element).closest('[data-pdf-text]') && pointers.current.size === 0 && event.pointerType === 'mouse') return
    pointers.current.set(event.pointerId, { x: event.clientX, y: event.clientY })
    if (layout !== 'scroll' || zoom > 1) event.currentTarget.setPointerCapture(event.pointerId)
  }

  function touchMove(event: PointerEvent<HTMLDivElement>) {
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
    pointers.current.delete(event.pointerId)
  }

  function resetZoom() {
    zoomFactor.current = 1
    zoomAnchor.current = undefined
    setZoom(1)
    if (!pdf) settingsWriter.update({ layout, direction, fit: fitMode, zoom: 1 })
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
    if (!pdf) settingsWriter.update({ layout: value, direction, fit: fitMode, zoom: 1 })
    else try { localStorage.setItem(`monterrey.comic.layout.${book.id}`, value) } catch { /* optional storage */ }
  }

  function fit(page: ComicPage, count: number) {
    return comicWidth(page, count, size.width, size.height, fitMode, zoom)
  }
  const scrollBase = Math.min(size.width, 1040)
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

  async function markFinished() {
    try {
      await api('PUT', `${bookPath(book.id)}/state`, { status: 'finished' })
      setFinish(false)
      setFinishError('')
    } catch (e) {
      setFinishError((e as Error).message)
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

  const outline = paged?.outline
  const find = paged?.find
  const pageText = paged?.pageText
  return <PdfQuotes.Provider value={pdfQuotes}><ReaderShell title={book.title} back={props.back} rememberKey={book.id}
    bookSidebar={desktop ? {
      thumbnail: ready && paged && !needGeometry ? (number) => {
        const page = pages[number - 1]
        return page ? paged.preview(page) : null
      } : undefined,
      quotesAvailable: pdf, quotes: quotes.items, quoteError: quotes.error, quoteSaved: quotes.saved, removing: quotes.removing,
      removeQuote: (quote) => void quotes.remove(quote),
      openQuote: (quote) => {
        if (quote.anchor.format === 'pdf') {
          setFocusedQuote(quote.id)
          moveTo(quote.anchor.page - 1)
        }
      },
      notes: {
        state: bookNotes, title: book.title, pageTarget: (page) => ({ kind: 'page', page }),
        go: ({ target }) => {
          if (target.kind === 'page') { setPdfMatch(undefined); moveTo(target.page - 1) }
          else if (target.anchor.format === 'pdf') {
            setPdfMatch({ ...target.anchor, text: target.text, before: '', after: '' })
            moveTo(target.anchor.page - 1)
          }
        },
      },
    } : undefined}
    page={index + 1} total={pageCount} ready={ready} rtl={rtl}
    contentsPanel={ready && outline ? (close) => <PdfContents outline={outline} page={index + 1}
      total={pageCount} jump={(page) => { moveTo(page - 1); close() }} /> : undefined}
    pageText={ready && pageText ? <PdfPageText key={index} page={index + 1} read={pageText} typography={props.typography} /> : undefined}
    search={ready && find ? (close) => <PdfSearch find={find} query={pdfQuery} setQuery={setPdfQuery} visit={(hit) => {
      setPdfMatch(hit)
      moveTo(hit.page - 1)
      close()
      requestAnimationFrame(() => viewport.current?.focus({ preventScroll: true }))
    }} /> : undefined}
    wheelTurns={!canPan} turn={turn} seek={(page) => moveTo(page - 1)}
    extraControls={!pdf && ready && <>
      <button className={styles.control} type="button" ref={thumbnailsButton} aria-expanded={thumbnails}
        onClick={() => setThumbnails(true)}>Thumbnails</button>
      {(['previous', 'next'] as const).map((side) => siblings?.[side] && <button key={side} type="button"
        className={styles.control} disabled={changingComic} title={siblings[side]}
        onClick={() => { void openSibling(side) }}>{side === 'previous' ? 'Previous comic' : 'Next comic'}</button>)}
    </>}
    pageZoom={(step) => { if (step === 0) resetZoom(); else stepZoom(step) }}
    bookmarks={desktop ? {
      bookId: book.id,
      current: paged && ready ? paged.locator(pages[index], index, pageCount) : undefined,
      jump: (locator) => {
        if (!paged || !ready) return false
        moveTo(paged.restore(pages, locator))
        if (offer) resolve(false)
        return true
      },
    } : undefined}
    palette={pagePalette(props.reading.pageTheme, props.appDark, desktop ? props.reading.warmth : 0)} warmth={warmthTint(props.reading.warmth)}
    status={pageCount - index - 1 === 1 ? '1 page left' : `${Math.max(0, pageCount - index - 1)} pages left`}
    announcement={pdfMatch?.page === index + 1 ? `Match on page ${pdfMatch.page}. ${pdfMatch.text}`
      : ready && offer ? resumePrompt(offer) : finish ? finishPrompt : undefined}
    seekPreview={(page) => pages[page - 1] && paged?.preview(pages[page - 1])}
    settings={<ReadingSettingsPanel settings={props.reading} update={props.setReading} appDark={props.appDark} type={false}
      formatNote={desktop ? presentationCapabilities[pdf ? 'pdf' : 'comic'].note : undefined}
      typography={pdf && props.typography ? { ...props.typography, transcript: true } : undefined}
      managed={props.typography?.managed} applyPreset={props.applyReadingPreset}
      pageScope={props.pageThemeScope}
      reset={props.resetReading} isDefault={props.readingIsDefault}>
      <label className={styles.option}>{pdf ? 'Page layout' : 'Comic layout'}
        <select value={layout} onChange={(e) => setMode(e.target.value as ComicLayout)}>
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
      {(!pdf || desktop) && <label className={styles.option}>Page fit
        <select data-setting="page-fit" value={fitMode} onChange={(event) => {
          const value = event.target.value as ComicFit
          setFitMode(value)
          if (!pdf) settingsWriter.update({ layout, direction, fit: value, zoom })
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
      <div className={styles.option}>
        <span>Zoom · {Math.round(zoom * 100)}%</span>
        <span className={styles.zoomButtons}>
          <button type="button" className={styles.control} aria-label="Zoom out" disabled={zoom <= 1} onClick={() => stepZoom(-1)}>−</button>
          <button type="button" className={styles.control} aria-label="Zoom in" disabled={zoom >= 4} onClick={() => stepZoom(1)}>+</button>
          <button type="button" className={styles.control} disabled={zoom === 1} onClick={resetZoom}>Reset zoom</button>
        </span>
      </div>
    </ReadingSettingsPanel>}
    notice={ready && offer ? <ResumeNotice offer={offer} jump={() => {
      moveTo(paged?.restore(pages, offer.locator) ?? 0)
      resolve(true)
    }} stay={() => resolve(false)} /> : finish ? <FinishNotice finish={() => { void markFinished() }}
      later={() => setFinish(false)} error={finishError} /> : undefined}
  >
    <div className={styles.comicViewport} ref={viewport} onScroll={observeScroll}
      role="region" aria-label={pdf ? 'PDF pages' : 'Comic pages'} tabIndex={ready ? 0 : undefined}
      data-reader-pan={canPan ? '' : undefined}
      data-zoom={zoom.toFixed(2)} data-layout={layout} data-fit={fitMode} data-direction={rtl ? 'rtl' : 'ltr'}
      style={{ touchAction: layout === 'scroll' || pdf ? 'pan-y' : 'none' }}
      onClick={tapTurn}
      onContextMenu={pdf && desktop ? (event) => {
        if (!(event.target instanceof Element)) return
        const text = event.target.closest('[data-pdf-text]')
        if (text) wordLookup.context(event.nativeEvent, text, (range) => {
          const quote = pdfQuoteAt(text, range)
          if (quote) return {
            quote: () => { void quotes.add(quote).then((ok) => { if (ok) document.getSelection()?.removeAllRanges() }) },
            note: () => { bookNotes.begin({ kind: 'text', ...quote }, true); document.getSelection()?.removeAllRanges() },
          }
        })
      } : undefined}
      onDoubleClick={pdf && desktop ? (event) => {
        if (!(event.target instanceof Element)) return
        const text = event.target.closest('[data-pdf-text]')
        if (text) wordLookup.double(event.nativeEvent, text)
      } : undefined}
      onPointerDown={touchStart} onPointerMove={touchMove} onPointerUp={endTouch} onPointerCancel={endTouch}
      onLostPointerCapture={endTouch}>
      {ready && (layout === 'scroll' ? <div className={styles.comicScroll} ref={scrollPages} style={{ width: scrollWidth }}>
        {pages.map((page, i) => <Fragment key={page.index}>
          {paged?.renderPage(page, scrollFit(page), Math.abs(i - index) > 2, pdfMatch?.page === i + 1 ? pdfMatch : undefined,
            i === index ? upscale.url : undefined)}
        </Fragment>)}
      </div> : <div className={styles.comicStage} data-paired={visible.length === 2 || undefined}>
        {displayOrder(visible, rtl).map((number) => <Fragment key={number}>
          {paged?.renderPage(pages[number], fit(pages[number], visible.length), false,
            pdfMatch?.page === number + 1 ? pdfMatch : undefined, number === index ? upscale.url : undefined)}
        </Fragment>)}
      </div>)}
    </div>
    {upscale.dialog}
    {pdf && desktop && wordLookup.overlay}
    {comicError && <p className={styles.readerNotice} role="alert">{comicError}</p>}
    {thumbnails && paged && <ComicThumbnails pages={pages} index={index} jump={moveTo} preview={(page) =>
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
  </ReaderShell></PdfQuotes.Provider>
}
