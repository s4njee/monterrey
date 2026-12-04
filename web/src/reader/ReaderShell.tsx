import { useEffect, useEffectEvent, useRef, useState, type CSSProperties, type ReactNode } from 'react'
import type { Chapter } from '../api'
import { ContentsList } from '../components/ContentsList'
import { onCommand } from '../platform'
import { ReaderDialog } from './ReaderDialog'
import { swipeStep } from './swipe'
import { useMedia } from './useMedia'
import styles from './reader.module.css'

type Panel = 'contents' | 'settings' | 'notes' | 'search'
type Props = {
  title: string
  back: string
  page: number
  total: number
  ready: boolean
  rtl?: boolean
  wheelTurns?: boolean
  settings: ReactNode
  contents?: { chapters: Chapter[]; jump: (chapter: Chapter) => void }
  notes?: (close: () => void) => ReactNode
  /** In-book search panel (EPUB). */
  search?: (close: () => void) => ReactNode
  openNotes?: boolean
  children: ReactNode
  notice?: ReactNode
  selection?: ReactNode
  seekPreview?: (page: number) => ReactNode
  turn: (step: number) => void
  seek: (page: number) => void
  /** Page palette from the reading settings; the reader chrome follows it. */
  palette?: { bg: string; ink: string; isDark: boolean }
  /** Warmth wash over the page (CSS colour), if any. */
  warmth?: string
  /** Right-hand footer status, e.g. "12 pages left". */
  status?: ReactNode
  /** Remembers per book (this key) whether the settings sidebar was open. */
  rememberKey?: string
}

function sidebarKey(key: string) {
  return `monterrey.sidebar.${key}`
}

function sidebarWasOpen(key?: string) {
  if (!key) return false
  try { return localStorage.getItem(sidebarKey(key)) === '1' } catch { return false }
}

/** Drawn, not a ⛶ character: most Linux systems have no font with that glyph. */
function FullscreenIcon({ exit }: { exit: boolean }) {
  const corners = exit
    ? 'M6 2v4H2M10 2v4h4M6 14v-4H2M10 14v-4h4'
    : 'M2 6V2h4M14 6V2h-4M2 10v4h4M14 10v4h-4'
  return <svg width="14" height="14" viewBox="0 0 16 16" aria-hidden="true" style={{ display: 'block' }}>
    <path d={corners} fill="none" stroke="currentColor" strokeWidth="1.5" strokeLinecap="round" strokeLinejoin="round" />
  </svg>
}

function textInput(target: EventTarget | null) {
  // An EPUB frame has its own DOM realm. Use the actual tag instead of instanceof.
  const element = target as Element | null
  return Boolean(element?.closest?.('input, textarea, select, [contenteditable="true"]'))
}

export function ReaderShell(props: Props) {
  const { page, total, ready, rtl, contents, notes, children, notice } = props
  const [panel, setPanel] = useState<Panel | undefined>(() => props.openNotes && notes ? 'notes'
    : sidebarWasOpen(props.rememberKey) && matchMedia('(min-width: 1000px)').matches ? 'settings' : undefined)
  const [scrub, setScrub] = useState<number>()
  const [fullscreen, setFullscreen] = useState(false)
  const root = useRef<HTMLElement>(null)
  const settingsButton = useRef<HTMLButtonElement>(null)
  const sidebarRef = useRef<HTMLElement>(null)
  // Reading settings open as a sidebar beside the page on wide windows, so the
  // page reflows and stays visible (backlog R1.1); a bottom sheet otherwise.
  const wide = useMedia('(min-width: 1000px)')
  const sidebar = panel === 'settings' && wide
  const surface = useRef<HTMLDivElement>(null)
  const lastWheel = useRef(0)
  const wheelDistance = useRef(0)

  function changePanel(next: Panel) {
    setPanel((current) => current === next ? undefined : next)
  }

  function closeSettings() {
    setPanel(undefined)
    settingsButton.current?.focus()
  }

  // Focus moves into the sidebar when it opens.
  useEffect(() => {
    if (sidebar) sidebarRef.current?.focus()
  }, [sidebar])

  // The sidebar's state is remembered per book (desktop D3). Only on wide
  // windows, where it is a sidebar; elsewhere settings are a passing sheet.
  const { rememberKey } = props
  useEffect(() => {
    if (!rememberKey || !wide) return
    try { localStorage.setItem(sidebarKey(rememberKey), sidebar ? '1' : '0') } catch { /* optional storage */ }
  }, [rememberKey, sidebar, wide])

  // Edit ▸ Find in Monterrey Desktop searches the book.
  const hasSearch = Boolean(props.search)
  useEffect(() => onCommand('find', () => { if (hasSearch) setPanel('search') }), [hasSearch])

  async function toggleFullscreen() {
    if (document.fullscreenElement) await document.exitFullscreen?.().catch(() => {})
    else await root.current?.requestFullscreen?.().catch(() => {})
  }

  const handleKey = useEffectEvent((event: KeyboardEvent) => {
    if (event.defaultPrevented || event.altKey || event.ctrlKey || event.metaKey || textInput(event.target)) return
    const key = event.key.toLowerCase()
    if (sidebar && key === 'escape') {
      closeSettings()
      event.preventDefault()
      return
    }
    // The sidebar isn't modal: pages still turn while it's open.
    if ((panel && !sidebar) || document.querySelector('dialog[open]')) return
    if (event.shiftKey && key !== ' ') return
    if (key === 't' && contents && !event.repeat) changePanel('contents')
    else if (key === 'a' && !event.repeat) changePanel('settings')
    else if (key === 'f' && document.fullscreenEnabled && !event.repeat) void toggleFullscreen()
    else if (ready && key === 'arrowleft') props.turn(rtl ? 1 : -1)
    else if (ready && key === 'arrowright') props.turn(rtl ? -1 : 1)
    else if (ready && key === 'pagedown') props.turn(1)
    else if (ready && key === 'pageup') props.turn(-1)
    else if (ready && key === ' ' && !(event.target as Element | null)?.closest?.('button, a, summary'))
      props.turn(event.shiftKey ? -1 : 1)
    else return
    event.preventDefault()
    event.stopPropagation()
  })

  const handleWheel = useEffectEvent((event: WheelEvent) => {
    if (!props.wheelTurns || !ready || (panel && !sidebar) || event.ctrlKey || event.metaKey) return
    const distance = event.deltaY || event.deltaX
    if (!distance) return
    event.preventDefault()
    event.stopPropagation()
    const now = performance.now()
    const quiet = now - lastWheel.current > 320
    const sign = Math.sign(distance)
    if (quiet || Math.sign(wheelDistance.current) !== sign) wheelDistance.current = 0
    lastWheel.current = now
    if (Math.abs(wheelDistance.current) >= 38) return
    wheelDistance.current += (event.deltaMode === 1 ? 16 : event.deltaMode === 2 ? 400 : 1) * distance
    if (Math.abs(wheelDistance.current) >= 38) props.turn(sign)
  })

  // Touch screens (iPad): a horizontal swipe turns the page, like the wheel.
  // It's off where the wheel doesn't turn pages (scrolled layout, zoomed comic).
  const swipe = useRef<{ x: number; y: number; at: number } | null>(null)
  const handleTouchStart = useEffectEvent((event: TouchEvent) => {
    const touch = event.touches[0]
    swipe.current = event.touches.length === 1 && touch ? { x: touch.clientX, y: touch.clientY, at: performance.now() } : null
  })
  const handleTouchEnd = useEffectEvent((event: TouchEvent) => {
    const start = swipe.current
    const touch = event.changedTouches[0]
    swipe.current = null
    if (!start || !touch || event.touches.length > 0) return
    if (!props.wheelTurns || !ready || (panel && !sidebar)) return
    // Selecting text by dragging isn't a swipe.
    const selection = (event.view ?? window).getSelection()
    if (selection && !selection.isCollapsed) return
    const step = swipeStep(touch.clientX - start.x, touch.clientY - start.y, performance.now() - start.at, Boolean(rtl))
    if (step) props.turn(step)
  })

  useEffect(() => {
    const element = surface.current
    if (!element) return
    const key = (event: KeyboardEvent) => handleKey(event)
    const wheel = (event: WheelEvent) => handleWheel(event)
    const touchStart = (event: TouchEvent) => handleTouchStart(event)
    const touchEnd = (event: TouchEvent) => handleTouchEnd(event)
    const syncFullscreen = () => setFullscreen(document.fullscreenElement === root.current)
    const frames = new Map<HTMLIFrameElement, () => void>()
    function bind(frame: HTMLIFrameElement) {
      let document: Document | null = null
      function clear() {
        document?.removeEventListener('keydown', key, true)
        document?.removeEventListener('wheel', wheel, true)
        document?.removeEventListener('touchstart', touchStart, true)
        document?.removeEventListener('touchend', touchEnd, true)
      }
      function onLoad() {
        clear()
        document = frame.contentDocument
        document?.addEventListener('keydown', key, true)
        document?.addEventListener('wheel', wheel, { passive: false, capture: true })
        document?.addEventListener('touchstart', touchStart, { passive: true, capture: true })
        document?.addEventListener('touchend', touchEnd, { passive: true, capture: true })
      }
      frame.addEventListener('load', onLoad)
      onLoad()
      frames.set(frame, () => { clear(); frame.removeEventListener('load', onLoad) })
    }
    function updateFrames() {
      for (const [frame, release] of frames) {
        if (!element?.contains(frame)) { release(); frames.delete(frame) }
      }
      for (const frame of Array.from(element?.querySelectorAll('iframe') ?? [])) {
        if (!frames.has(frame)) bind(frame)
      }
    }
    window.addEventListener('keydown', key, true)
    element.addEventListener('wheel', wheel, { passive: false })
    element.addEventListener('touchstart', touchStart, { passive: true })
    element.addEventListener('touchend', touchEnd, { passive: true })
    document.addEventListener('fullscreenchange', syncFullscreen)
    const mutations = new MutationObserver(updateFrames)
    mutations.observe(element, { childList: true, subtree: true })
    updateFrames()
    return () => {
      window.removeEventListener('keydown', key, true)
      element.removeEventListener('wheel', wheel)
      element.removeEventListener('touchstart', touchStart)
      element.removeEventListener('touchend', touchEnd)
      document.removeEventListener('fullscreenchange', syncFullscreen)
      mutations.disconnect()
      for (const release of frames.values()) release()
    }
  }, [])

  const displayedPage = Math.max(1, Math.min(total || 1, scrub ?? page))
  function commitSeek() {
    if (scrub === undefined) return
    props.seek(displayedPage)
    setScrub(undefined)
  }

  const palette = props.palette
  return <main className={styles.shell} ref={root} data-sidebar={sidebar || undefined}
    data-theme={palette ? (palette.isDark ? 'paper-night' : 'paper') : undefined}
    style={palette ? { '--color-bg': palette.bg, '--color-ink': palette.ink } as CSSProperties : undefined}>
    <header className={styles.readerHeader}>
      <a href={props.back} className={styles.back} aria-label="Back to book details">‹ <span>Book details</span></a>
      <h1>{props.title}</h1>
      <div className={styles.controls}>
        {contents && <button type="button" className={styles.control} onClick={() => changePanel('contents')}
          aria-expanded={panel === 'contents'} title="Contents (T)">Contents</button>}
        {notes && <button type="button" className={styles.control} onClick={() => changePanel('notes')}
          aria-expanded={panel === 'notes'}>Notes</button>}
        {props.search && <button type="button" className={styles.control} onClick={() => changePanel('search')}
          aria-expanded={panel === 'search'} title="Search in book">Search</button>}
        <button type="button" className={styles.control} aria-label="Reading settings" ref={settingsButton}
          aria-expanded={panel === 'settings'} aria-controls={sidebar ? 'reading-settings' : undefined}
          title="Reading settings (A)" onClick={() => changePanel('settings')}>Aa</button>
        {document.fullscreenEnabled && <button type="button" className={styles.control}
          aria-label={fullscreen ? 'Exit fullscreen' : 'Fullscreen'}
          title="Fullscreen (F)" onClick={() => { void toggleFullscreen() }}><FullscreenIcon exit={fullscreen} /></button>}
      </div>
    </header>
    <div className={styles.surface} ref={surface}>
      {children}
      {props.warmth && <div className={styles.warmthWash} data-warmth="" style={{ background: props.warmth }} aria-hidden="true" />}
      {ready && <>
        <button type="button" className={`${styles.edge} ${styles.left}`}
          aria-label={rtl ? 'Next page' : 'Previous page'} onClick={() => props.turn(rtl ? 1 : -1)}>‹</button>
        <button type="button" className={`${styles.edge} ${styles.right}`}
          aria-label={rtl ? 'Previous page' : 'Next page'} onClick={() => props.turn(rtl ? -1 : 1)}>›</button>
      </>}
      {notice && <div className={styles.readerNotice}>{notice}</div>}
    </div>
    <footer className={styles.footer}>
      {props.selection}
      {scrub !== undefined && props.seekPreview && <div className={styles.preview}>{props.seekPreview(displayedPage)}</div>}
      <input className={styles.scrubber} type="range" dir="ltr" min="1" max={total || 1}
        disabled={!ready || total <= 1} value={displayedPage} aria-label="Go to page"
        aria-valuetext={`Page ${displayedPage} of ${total || 1}`}
        style={{ '--seek-progress': `${total > 1 ? (displayedPage - 1) * 100 / (total - 1) : 0}%` } as CSSProperties}
        onChange={(event) => setScrub(Number(event.target.value))}
        onPointerUp={commitSeek} onKeyUp={commitSeek} onBlur={commitSeek}
        onPointerCancel={() => setScrub(undefined)} />
      <div className={styles.pageNumber} aria-live="polite">
        <span>{ready && total > 0 ? `Page ${displayedPage} of ${total}` : 'Opening book…'}</span>
        {ready && props.status && <span>{props.status}</span>}
      </div>
    </footer>
    {sidebar && <aside id="reading-settings" className={styles.sidebar} ref={sidebarRef} tabIndex={-1}
      aria-labelledby="reading-settings-title">
      <div className={styles.sidebarHeader}>
        <h2 id="reading-settings-title" className="t-section-title">Reading settings</h2>
        <button type="button" className={styles.doneButton} onClick={closeSettings}>Done</button>
      </div>
      {props.settings}
    </aside>}
    {panel === 'settings' && !wide && <ReaderDialog title="Reading settings" preview close={() => setPanel(undefined)}>{props.settings}</ReaderDialog>}
    {panel === 'contents' && contents && <ReaderDialog title="Contents" close={() => setPanel(undefined)}>
      <ContentsList chapters={contents.chapters} page={page}
        render={(chapter) => <button type="button" onClick={() => {
          setPanel(undefined)
          contents.jump(chapter)
        }}>{chapter.title}</button>} />
    </ReaderDialog>}
    {panel === 'search' && props.search && <ReaderDialog title="Search in book" close={() => setPanel(undefined)}>
      {props.search(() => setPanel(undefined))}
    </ReaderDialog>}
    {panel === 'notes' && notes && <ReaderDialog title="Notes and highlights" close={() => setPanel(undefined)}>
      {notes(() => setPanel(undefined))}
    </ReaderDialog>}
  </main>
}
