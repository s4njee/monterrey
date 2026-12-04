import { Fragment, useEffect, useEffectEvent, useLayoutEffect, useMemo, useRef, useState, type MouseEvent, type PointerEvent } from 'react'
import { api, bookPath } from '../api'
import { comicGroups, comicImageURL, comicLocator, pageAspect, restoreComic, type ComicLayout, type ComicManifest, type ComicPage } from './comicPages'
import type { PagedBook } from './pagedBook'
import { comicPairs, displayOrder, SPREAD_QUERY } from './spreads'
import { useMedia } from './useMedia'
import { ReaderShell } from './ReaderShell'
import { tapSide } from './swipe'
import { ResumeNotice } from './ReaderOptions'
import { ReadingSettingsPanel } from './ReadingSettingsPanel'
import { pagePalette, warmthTint } from './readingSettings'
import type { BookReaderView } from './types'
import styles from './reader.module.css'

type Point = { x: number; y: number }
const distance = (a: Point, b: Point) => Math.hypot(a.x - b.x, a.y - b.y)

function ComicImage({ page, width, lazy }: { page: ComicPage; width: number; lazy: boolean }) {
  const source = comicImageURL(page, width)
  const [failure, setFailure] = useState('')
  const [retry, setRetry] = useState(0)
  const url = retry ? `${source}&retry=${retry}` : source
  return <div className={styles.comicPage} data-comic-page={page.index + 1}
    style={{ width, aspectRatio: pageAspect(page) }}>
    {failure === url ? <button className={styles.control} type="button" onClick={() => setRetry((n) => n + 1)}>
      Retry page {page.index + 1}
    </button> : <img src={url} alt={`Comic page ${page.index + 1}`} draggable={false}
      loading={lazy ? 'lazy' : 'eager'} decoding="async" onError={() => setFailure(url)} />}
  </div>
}

async function openComic(id: string, signal: AbortSignal): Promise<PagedBook> {
  const manifest = await api<ComicManifest>('GET', `${bookPath(id)}/pages`, undefined, { signal })
  return {
    manifest,
    renderPage: (page, width, lazy) => <ComicImage page={page} width={width} lazy={lazy} />,
    preview: (page) => <img src={comicImageURL(page, 160, 1)} alt="" />,
    prefetch: (page, width) => {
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
  const viewport = useRef<HTMLDivElement>(null)
  const scrollPages = useRef<HTMLDivElement>(null)
  const [paged, setPaged] = useState<PagedBook>()
  const manifest = paged?.manifest
  const [error, setError] = useState('')
  const [revision, setRevision] = useState(0)
  const [index, setIndex] = useState(0)
  const [layout, setLayout] = useState(() => savedLayout(book.id))
  const [zoom, setZoom] = useState(1)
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
  const pages = useMemo(() => manifest?.pages ?? [], [manifest])
  const rtl = manifest?.readingDirection === 'rtl'
  const landscape = useMedia(SPREAD_QUERY)
  const pairs = comicPairs(layout, landscape, size.width)
  const groups = useMemo(() => comicGroups(pages, pairs), [pages, pairs])
  const groupIndex = groups.findIndex((group) => group.includes(index))
  const visible = groups[groupIndex] ?? []
  const pageCount = pages.length
  const ready = Boolean(pageCount && size.width)

  useEffect(() => {
    const controller = new AbortController()
    let opened: PagedBook | undefined
    const open = pdf
      ? import('./pdfBook').then(({ openPdf }) => openPdf(book.id, controller.signal))
      : openComic(book.id, controller.signal)
    open.then((result) => {
      if (controller.signal.aborted) {
        result.close()
        return
      }
      opened = result
      const pages = result.manifest.pages
      if (!pages.length) {
        setError(pdf ? 'This PDF has no pages.' : 'This comic has no readable pages.')
        return
      }
      setIndex(start.page ? Math.min(pages.length - 1, start.page - 1) : result.restore(pages, initial))
      setPaged(result)
    }).catch((e) => {
      if (!controller.signal.aborted) setError((e as Error).message)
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
    if (layout === 'scroll') moveTo(index + step)
    else if (step > 0 && groupIndex === groups.length - 1) moveTo(pageCount - 1)
    else moveTo(groups[Math.max(0, Math.min(groups.length - 1, groupIndex + step))]?.[0] ?? index)
  }

  // A tap or click on the left or right third of the page turns it (mirrored for
  // right-to-left books), as in other comic readers. Not while zoomed in, where a
  // drag pans, nor in the scrolled layout.
  function tapTurn(event: MouseEvent<HTMLDivElement>) {
    if (layout === 'scroll' || zoom > 1 || event.button !== 0) return
    const rect = event.currentTarget.getBoundingClientRect()
    const side = tapSide((event.clientX - rect.left) / rect.width)
    if (side) turn(rtl ? -side : side)
  }

  function touchStart(event: PointerEvent<HTMLDivElement>) {
    if (event.pointerType === 'mouse' && (zoom <= 1 || event.button !== 0)) return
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
    } else if (zoom > 1 && viewport.current && (layout !== 'scroll' || event.pointerType === 'mouse')) {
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
  }

  function setMode(value: ComicLayout) {
    resetZoom()
    setLayout(value)
    viewport.current?.scrollTo({ left: 0, top: 0 })
    try { localStorage.setItem(`monterrey.comic.layout.${book.id}`, value) } catch { /* optional storage */ }
  }

  function fit(page: ComicPage, count: number) {
    const box = Math.max(1, (size.width - (count - 1) * 8) / count)
    return Math.max(1, Math.min(box, Math.max(1, size.height) * pageAspect(page))) * zoom
  }
  const scrollWidth = Math.min(size.width, 1040) * zoom

  const prefetch = useEffectEvent(() => {
    if (!ready || !paged) return
    const active = new Set(visible)
    for (let next = Math.max(0, index - 2); next <= Math.min(pageCount - 1, index + 4); next++) {
      if (layout !== 'scroll' && active.has(next)) continue
      const page = pages[next]
      const width = layout === 'scroll' ? scrollWidth : fit(page, groups.find((group) => group.includes(next))?.length ?? 1)
      paged.prefetch(page, width)
    }
  })
  useEffect(() => { prefetch() }, [index, layout, size, zoom, manifest])

  async function markFinished() {
    try {
      await api('PUT', `${bookPath(book.id)}/state`, { status: 'finished' })
      setFinish(false)
      setFinishError('')
    } catch (e) {
      setFinishError((e as Error).message)
    }
  }

  return <ReaderShell title={book.title} back={props.back} rememberKey={book.id}
    page={index + 1} total={pageCount} ready={ready} rtl={rtl}
    wheelTurns={layout !== 'scroll' && zoom === 1} turn={turn} seek={(page) => moveTo(page - 1)}
    palette={pagePalette(props.reading.pageTheme, props.appDark)} warmth={warmthTint(props.reading.warmth)}
    status={pageCount - index - 1 === 1 ? '1 page left' : `${Math.max(0, pageCount - index - 1)} pages left`}
    seekPreview={(page) => pages[page - 1] && paged?.preview(pages[page - 1])}
    settings={<ReadingSettingsPanel settings={props.reading} update={props.setReading} appDark={props.appDark} type={false}
      reset={props.resetReading} isDefault={props.readingIsDefault}>
      <label className={styles.option}>{pdf ? 'Page layout' : 'Comic layout'}
        <select value={layout} onChange={(e) => setMode(e.target.value as ComicLayout)}>
          <option value="auto">Auto</option>
          <option value="single">Single page</option>
          <option value="spread">Two pages</option>
          <option value="scroll">Vertical scroll</option>
        </select>
      </label>
      <div className={styles.option}>
        <span>Zoom · {Math.round(zoom * 100)}%</span>
        <button type="button" className={styles.control} onClick={resetZoom}>Reset zoom</button>
      </div>
    </ReadingSettingsPanel>}
    notice={ready && offer ? <ResumeNotice offer={offer} jump={() => {
      moveTo(paged?.restore(pages, offer.locator) ?? 0)
      resolve(true)
    }} stay={() => resolve(false)} /> : finish ? <>
      <p>You reached the last page.</p>
      {finishError && <p role="alert">{finishError}</p>}
      <div className={styles.noticeActions}>
        <button type="button" className={styles.control} onClick={() => { void markFinished() }}>Mark as finished</button>
        <button type="button" className={styles.control} onClick={() => setFinish(false)}>Later</button>
      </div>
    </> : undefined}
  >
    <div className={styles.comicViewport} ref={viewport} onScroll={observeScroll}
      data-zoom={zoom.toFixed(2)} data-layout={layout}
      style={{ touchAction: layout === 'scroll' ? 'pan-y' : 'none' }}
      onClick={tapTurn}
      onPointerDown={touchStart} onPointerMove={touchMove} onPointerUp={endTouch} onPointerCancel={endTouch}
      onLostPointerCapture={endTouch}>
      {ready && (layout === 'scroll' ? <div className={styles.comicScroll} ref={scrollPages} style={{ width: scrollWidth }}>
        {pages.map((page, i) => <Fragment key={page.index}>
          {paged?.renderPage(page, scrollWidth, Math.abs(i - index) > 2)}
        </Fragment>)}
      </div> : <div className={styles.comicStage} data-paired={visible.length === 2 || undefined}>
        {displayOrder(visible, rtl).map((number) => <Fragment key={number}>
          {paged?.renderPage(pages[number], fit(pages[number], visible.length), false)}
        </Fragment>)}
      </div>)}
    </div>
    {error && <div className={styles.readerError} role="alert">
      <p>{error}</p>
      <button type="button" className={styles.control} onClick={() => {
        setError('')
        setRevision((n) => n + 1)
      }}>Retry</button>
    </div>}
  </ReaderShell>
}
