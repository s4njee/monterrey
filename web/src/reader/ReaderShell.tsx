import { mediaAt } from './bookMedia'
import { contrast, contrastingInk, legibleColor, mixColor } from '../colors'
import { readerThemes } from '../styles/tokens'
import { pageColorDefaults } from './readingDefaults'
import { useContext, useEffect, useEffectEvent, useId, useImperativeHandle, useRef, useState, type CSSProperties, type ReactNode, type RefObject } from 'react'
import type { Chapter } from '../api'
import { ContentsList } from '../components/ContentsList'
import { isSettingsShortcut, openDesktopSettings } from '../desktopSettings'
import { OPENED_ANCHOR, OpenResultsContext } from '../desktopOpen'
import { desktop, onCommand } from '../platform'
import { EInkRefresh } from './EInkRefresh'
import { MarkCorner } from './MarkCorner'
import { MarksPanel, type ReaderMarks } from './MarksPanel'
import { ReaderDialog } from './ReaderDialog'
import { arrowStep, useInputSettings } from '../inputSettings'
import { pagedCommand, textSizeKey } from './pagedShortcuts'
import { findPage, pagesHint, type FoundPage, type PrintedPages } from './printedPages'
import { footerShown, footerText, nextFooter, savedFooter, saveFooter, type PlaceBook } from './readingPlace'
import { SpeakerIcon, type ReaderAloud } from './useReadAloud'
import { apart, pinchStep, swipeStep } from './swipe'
import { useMedia } from './useMedia'
import styles from './reader.module.css'
import { BookSidebar, type BookSidebarContent, type BookTab } from './BookSidebar'

type Panel = 'contents' | 'settings' | 'notes' | 'search' | 'page' | 'text' | 'marks'
const chromeIdleMs = 2800
const backShownMs = 8000 // the way back stays up for longer after a jump
type Props = {
  title: string
  back: string
  /** Where the way back goes, when it isn't the book's details. */
  backLabel?: string
  page: number
  total: number
  ready: boolean
  rtl?: boolean
  wheelTurns?: boolean
  settings: ReactNode
  contents?: { chapters: Chapter[]; jump: (chapter: Chapter) => void }
  contentsPanel?: (close: () => void) => ReactNode
  pageText?: ReactNode
  extraControls?: ReactNode
  notes?: (close: () => void) => ReactNode
  /** In-book search panel. */
  search?: (close: () => void) => ReactNode
  /** Opens the search panel each time it changes (Search from the selection menu). */
  searchRequest?: number
  openNotes?: boolean
  children: ReactNode
  notice?: ReactNode
  /** Changed text in a live region that is already present before a notice opens. */
  announcement?: string
  selectPassage?: () => void
  selection?: ReactNode
  selectionActive?: boolean
  seekPreview?: (page: number) => ReactNode
  turn: (step: number) => void
  seek: (page: number) => void
  /** Enables direct page keys in comics and PDFs without changing native window zoom. */
  pageZoom?: (step: -1 | 0 | 1) => void
  /** Text that reflows: one text size up or down, or back to the default (B3.7). */
  textSize?: (step: -1 | 0 | 1) => void
  /** Moves the reading ruler; the page turns past its last line, or its first (B3.11). */
  ruler?: (forward: boolean) => boolean
  /** Scrolls by itself: Space starts and pauses it (B3.11). */
  autoScroll?: ReactNode
  marks?: ReaderMarks
  /** The way back after a jump (B4.1). */
  jumpBack?: { label: string; go: () => void }
  /** The printed page or pages being shown, such as "213–214". */
  printed?: string
  /** Any page's number as the book prints it. */
  printedAt?: (page: number) => string | undefined
  /** Printed numbers for Go to page. Without it, a page of the file. */
  goTo?: { labels: readonly string[]; go: (index: number) => void }
  /** What the footer's time and pages left are counted from (B4.5). */
  place: PlaceBook
  /** How far through the book the page is, from 0 to 1. */
  progress: number
  /** How far through its chapter the screen is, where one numbered page can take several turns. */
  chapterProgress?: number
  /** Page palette, separate from the desktop chrome. */
  palette?: { bg: string; ink: string; isDark: boolean }
  /** Warmth wash over the page (CSS colour), if any. */
  warmth?: string
  /** Remembers per book (this key) whether the settings sidebar was open. */
  rememberKey?: string
  bookSidebar?: BookSidebarContent
  /** Filled with what a tap in the middle of the page does: show or hide the controls (B2.8). */
  toggleControls?: RefObject<(() => void) | null>
  /** Whether a click on a button at the page's side is news, and not a tap the page already took. */
  sideClicked?: () => boolean
  /** Reads the book aloud (B15.5). */
  aloud?: ReaderAloud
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
  return Boolean(element?.closest?.('input, textarea, select, [contenteditable="true"], [contenteditable="plaintext-only"]'))
}

function GoToPage({ current, pages, go, close }: {
  current: string; pages: PrintedPages; go: (found: FoundPage) => void; close: () => void
}) {
  const [value, setValue] = useState(current)
  const [error, setError] = useState(false)
  const hint = useId()
  const range = pagesHint(pages)
  return <ReaderDialog title="Go to page" initialFocus="input" close={close}>
    <form className={styles.pageJump} onSubmit={(event) => {
      event.preventDefault()
      const found = findPage(pages, value)
      if (!found) { setError(true); return }
      go(found)
      close()
    }}>
      <label>Page number <input type="text" inputMode={pages.labels.length ? 'text' : 'numeric'} value={value} aria-describedby={hint}
        aria-invalid={error || undefined} onFocus={(event) => event.currentTarget.select()}
        onChange={(event) => { setValue(event.target.value); setError(false) }} /></label>
      <p id={hint} role={error ? 'alert' : undefined}>{error ? `This book has pages ${range}.` : `Pages ${range}.`}</p>
      <button type="submit" className={styles.control}>Go</button>
    </form>
  </ReaderDialog>
}

export function ReaderShell(props: Props) {
  const hasOpenResults = useContext(OpenResultsContext)
  const { page, total, ready, rtl, contents, notes, children, notice } = props
  const hasContents = Boolean(contents || props.contentsPanel)
  const [panel, setPanel] = useState<Panel | undefined>(() => props.openNotes && notes ? 'notes'
    : sidebarWasOpen(props.rememberKey) && matchMedia('(min-width: 1000px)').matches ? 'settings' : undefined)
  const [scrub, setScrub] = useState<number>()
  const [fullscreen, setFullscreen] = useState(false)
  const [chromeIdle, setChromeIdle] = useState(false)
  const chromeTimer = useRef<number | undefined>(undefined)
  const dialogTrigger = useRef<HTMLElement | null>(null)
  const root = useRef<HTMLElement>(null)
  const settingsButton = useRef<HTMLButtonElement>(null)
  const heading = useRef<HTMLHeadingElement>(null)
  const sidebarRef = useRef<HTMLElement>(null)
  const bookSidebar = desktop ? props.bookSidebar : undefined
  const bookSidebarButton = useRef<HTMLButtonElement>(null)
  const [bookView, setBookView] = useState<{ open: boolean; tab: BookTab; seenQuote: number; seenNote: number }>(() => {
    let open = matchMedia('(min-width: 900px)').matches
    try {
      const preference = localStorage.getItem('monterrey.book-sidebar')
      if (preference !== null) open = preference === '1'
    } catch { /* use the viewport default */ }
    return { open, tab: 'Pages', seenQuote: 0, seenNote: 0 }
  })
  const quoteSaved = bookSidebar?.quoteSaved ?? 0
  const noteRequested = bookSidebar?.notes?.state.request ?? 0
  const showNewQuote = quoteSaved > bookView.seenQuote
  const showNewNote = noteRequested > bookView.seenNote
  const bookTab = showNewNote && (!showNewQuote || noteRequested >= quoteSaved) ? 'Notes'
    : showNewQuote ? 'Quotes' : bookView.tab
  const bookSidebarOpen = showNewNote || showNewQuote || bookView.open
  function setBookTab(tab: BookTab) {
    setBookView({ open: bookSidebarOpen, tab, seenQuote: quoteSaved, seenNote: noteRequested })
  }
  function openBookTab(tab: BookTab) {
    setBookView({ open: true, tab, seenQuote: quoteSaved, seenNote: noteRequested })
    requestAnimationFrame(() => root.current?.querySelector<HTMLElement>('#book-sidebar [role=tab][aria-selected=true]')?.focus())
  }
  function afterMark() {
    if (!matchMedia('(max-width: 820px)').matches) return
    setBookView({ open: false, tab: 'Bookmarks', seenQuote: quoteSaved, seenNote: noteRequested })
    bookSidebarButton.current?.focus({ preventScroll: true })
  }
  function toggleBookSidebar(open: boolean) {
    setBookView({ open, tab: bookTab, seenQuote: quoteSaved, seenNote: noteRequested })
    try { localStorage.setItem('monterrey.book-sidebar', open ? '1' : '0') } catch { /* optional storage */ }
    if (!open) bookSidebarButton.current?.focus()
  }
  // Reading settings open as a sidebar beside the page on wide windows, so the
  // page reflows and stays visible (backlog R1.1); a bottom sheet otherwise.
  const wide = useMedia('(min-width: 1000px)')
  const sidebar = panel === 'settings' && wide
  const surface = useRef<HTMLDivElement>(null)
  const lastWheel = useRef(0)
  const wheelDistance = useRef(0)
  const input = useInputSettings()
  const keepChrome = !desktop || !ready || Boolean(panel || notice || props.selectionActive || props.aloud?.bar || scrub !== undefined || (bookSidebar && bookSidebarOpen))

  // On the web the controls stay until a finger hides them; a mouse brings them back.
  const [bare, setBare] = useState(false)
  useImperativeHandle(props.toggleControls, () => desktop ? () => {} : () => setBare((on) => !on), [])
  const hidden = desktop ? chromeIdle && !keepChrome : bare && ready && !panel && !notice && !props.selectionActive

  function turnFromSide(step: number) {
    if (props.sideClicked?.() ?? true) props.turn(step)
  }

  const [searchRequest, setSearchRequest] = useState(props.searchRequest)
  if (props.searchRequest !== searchRequest) {
    setSearchRequest(props.searchRequest)
    if (props.searchRequest) setPanel('search')
  }

  function changePanel(next: Panel) {
    setPanel((current) => current === next ? undefined : next)
  }

  function closeSettings() {
    setPanel(undefined)
    settingsButton.current?.focus()
  }

  function openReaderDialog(next: 'page' | 'search' | 'text' | 'notes' | 'marks', trigger = document.activeElement as HTMLElement | null) {
    dialogTrigger.current = trigger
    setPanel(next)
  }

  function closeReaderDialog() { setPanel(undefined) }

  useEffect(() => {
    if (panel === 'page' || panel === 'search' || panel === 'text' || panel === 'notes' || panel === 'marks' || !dialogTrigger.current) return
    dialogTrigger.current.focus({ preventScroll: true })
    dialogTrigger.current = null
  }, [panel])

  function openMarks(trigger?: HTMLElement) {
    if (bookSidebar) openBookTab('Bookmarks')
    else openReaderDialog('marks', trigger)
  }

  const [footer, setFooter] = useState(savedFooter)
  const holdChrome = useRef(0)
  const revealChrome = useEffectEvent((event?: Event) => {
    if (!desktop) {
      if (!event || (event as PointerEvent).pointerType === 'mouse') setBare(false)
      return
    }
    window.clearTimeout(chromeTimer.current)
    setChromeIdle(false)
    if (!keepChrome) chromeTimer.current = window.setTimeout(() => {
      const active = root.current?.ownerDocument.activeElement
      if ((active !== heading.current && active?.closest('[data-reader-chrome]') && active.matches(':focus-visible')) ||
        root.current?.querySelector('[data-reader-chrome]:hover') || document.querySelector('dialog[open]')) return
      setChromeIdle(true)
    }, Math.max(chromeIdleMs, holdChrome.current - performance.now()))
  })

  useEffect(() => {
    const reset = window.setTimeout(() => revealChrome(), 0)
    return () => {
      window.clearTimeout(reset)
      window.clearTimeout(chromeTimer.current)
    }
  }, [keepChrome])

  const backTo = props.jumpBack?.label
  useEffect(() => {
    if (!backTo) return
    const reveal = window.setTimeout(() => {
      holdChrome.current = performance.now() + backShownMs
      revealChrome()
    }, 0)
    return () => window.clearTimeout(reveal)
  }, [backTo])

  // Focus moves into the sidebar when it opens.
  useEffect(() => {
    if (sidebar) sidebarRef.current?.focus()
  }, [sidebar])

  useEffect(() => {
    if (document.activeElement === document.body) heading.current?.focus({ preventScroll: true })
  }, [])

  // The sidebar's state is remembered per book (desktop D3). Only on wide
  // windows, where it is a sidebar; elsewhere settings are a passing sheet.
  const { rememberKey } = props
  useEffect(() => {
    if (!rememberKey || !wide) return
    try { localStorage.setItem(sidebarKey(rememberKey), sidebar ? '1' : '0') } catch { /* optional storage */ }
  }, [rememberKey, sidebar, wide])

  // Edit ▸ Find in Monterrey Desktop searches the book.
  const hasSearch = Boolean(props.search)
  const showSearch = useEffectEvent(() => { if (hasSearch) openReaderDialog('search') })
  useEffect(() => onCommand('find', showSearch), [])

  async function toggleFullscreen() {
    if (document.fullscreenElement) await document.exitFullscreen?.().catch(() => {})
    else await root.current?.requestFullscreen?.().catch(() => {})
  }

  const handleKey = useEffectEvent((event: KeyboardEvent) => {
    revealChrome()
    // Publication iframe key events do not bubble into the app window.
    if (desktop && event.currentTarget !== window && isSettingsShortcut(event)) {
      event.preventDefault()
      event.stopPropagation()
      openDesktopSettings()
      return
    }
    if (hasSearch && (event.ctrlKey || event.metaKey) && !event.altKey && !event.shiftKey &&
      !event.defaultPrevented && !event.isComposing && event.key.toLowerCase() === 'f') {
      if (!document.querySelector('dialog[open]')) openReaderDialog('search')
      event.preventDefault()
      event.stopPropagation()
      return
    }
    // In the desktop app these zoom the whole window, from its View menu.
    const size = !desktop && props.textSize && ready && (event.ctrlKey || event.metaKey) && !event.altKey &&
      !event.defaultPrevented && !document.querySelector('dialog[open]') && !textInput(event.target) ? textSizeKey(event.key) : undefined
    if (size !== undefined) {
      props.textSize?.(size)
      event.preventDefault()
      event.stopPropagation()
      return
    }
    if (event.defaultPrevented || event.isComposing || event.altKey || event.ctrlKey || event.metaKey) return
    const key = event.key.toLowerCase()
    if (document.querySelector('dialog[open]')) return
    if ((event.target as Element | null)?.closest?.('[role=menu]')) return
    if ((event.target as Element | null)?.closest?.('[data-book-sidebar]')) return
    if (sidebar && key === 'escape') {
      closeSettings()
      event.preventDefault()
      return
    }
    // The sidebar isn't modal: pages still turn while it's open.
    if (panel && !sidebar) return
    if (textInput(event.target)) return
    // A player in the book plays, seeks and turns its sound up with these.
    if ((key === ' ' || key === 'enter' || key.startsWith('arrow') || key === 'home' || key === 'end') && mediaAt(event.target)) return
    // Focused scroll regions use browser arrow navigation to pan a zoomed page.
    if (key.startsWith('arrow') && (event.target as Element | null)?.closest?.('[data-reader-pan]')) return
    if ((key.startsWith('arrow') || key === 'home' || key === 'end') &&
      (event.target as Element | null)?.closest?.('[role=radiogroup]')) return
    const command = ready ? pagedCommand(event.key, event.shiftKey) : undefined
    // Text that reflows has a text size instead of a zoom.
    const zoom = props.pageZoom ?? props.textSize
    if (command && (props.pageZoom || command === 'go' || (zoom && command.startsWith('zoom')))) {
      if (command === 'first') props.seek(1)
      else if (command === 'last') props.seek(total)
      else if (command === 'go') { if (!event.repeat) openReaderDialog('page') }
      else zoom?.(command === 'zoomIn' ? 1 : command === 'zoomOut' ? -1 : 0)
      event.preventDefault()
      event.stopPropagation()
      return
    }
    if (event.shiftKey && key !== ' ') return
    if (ready && props.ruler && (key === 'arrowdown' || key === 'arrowup')) {
      if (!props.ruler(key === 'arrowdown')) props.turn(key === 'arrowdown' ? 1 : -1)
      event.preventDefault()
      event.stopPropagation()
      return
    }
    if (ready && key === ' ' && props.autoScroll) {
      window.dispatchEvent(new CustomEvent('monterrey:reader-space', { detail: event }))
      if (event.defaultPrevented) return
    }
    // Text that scrolls keeps the browser's up and down.
    const arrow = arrowStep(key, props.wheelTurns ? input.arrows : 'sides', Boolean(rtl))
    if (key === 'backspace' && props.jumpBack && !event.repeat) props.jumpBack.go()
    else if (key === 't' && hasContents && !event.repeat) changePanel('contents')
    else if (key === 'n' && bookSidebar?.notes && !event.repeat) openBookTab('Notes')
    else if (key === 'n' && notes && !event.repeat) changePanel('notes')
    else if (key === 'b' && props.marks && ready && !event.repeat) openMarks()
    else if (key === 's' && props.pageText && !event.repeat) openReaderDialog('text')
    else if (key === 's' && props.selectPassage && !event.repeat) props.selectPassage()
    else if (key === 'r' && props.aloud && ready && !event.repeat) props.aloud.toggle()
    else if (key === 'a' && !event.repeat) { if (sidebar) closeSettings(); else changePanel('settings') }
    else if (key === 'f' && document.fullscreenEnabled && !event.repeat) void toggleFullscreen()
    else if (ready && arrow !== undefined) { if (arrow) props.turn(arrow) }
    else if (ready && key === 'pagedown') props.turn(1)
    else if (ready && key === 'pageup') props.turn(-1)
    else if (ready && key === ' ' && !(event.target as Element | null)?.closest?.('button, a, summary'))
      props.turn(event.shiftKey ? -1 : 1)
    else return
    event.preventDefault()
    event.stopPropagation()
  })

  const pinched = useRef(0)
  const handleWheel = useEffectEvent((event: WheelEvent) => {
    // A pinch on a trackpad comes as a wheel with Ctrl (B3.7).
    if (event.ctrlKey && props.textSize && ready && (!panel || sidebar)) {
      event.preventDefault()
      event.stopPropagation()
      const moved = (event.deltaMode === 1 ? 16 : 1) * event.deltaY
      pinched.current = performance.now() - lastWheel.current > 320 || Math.sign(moved) !== Math.sign(pinched.current)
        ? moved : pinched.current + moved
      lastWheel.current = performance.now()
      if (Math.abs(pinched.current) < 60) return
      props.textSize(pinched.current < 0 ? 1 : -1)
      pinched.current = 0
      return
    }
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
    if (Math.abs(wheelDistance.current) >= 38 && input.wheel !== 'off') props.turn(input.wheel === 'reverse' ? -sign : sign)
  })

  // Touch screens (iPad): a horizontal swipe turns the page, like the wheel.
  // It's off where the wheel doesn't turn pages (scrolled layout, zoomed comic).
  const swipe = useRef<{ x: number; y: number; at: number } | null>(null)
  const pinch = useRef(0)
  const handleTouchStart = useEffectEvent((event: TouchEvent) => {
    // Dragging along a player's time isn't a swipe.
    const touch = event.touches[0], other = event.touches[1]
    pinch.current = event.touches.length === 2 && touch && other ? apart(touch, other) : 0
    swipe.current = event.touches.length === 1 && touch && !mediaAt(event.target) ? { x: touch.clientX, y: touch.clientY, at: performance.now() } : null
  })
  const handleTouchEnd = useEffectEvent((event: TouchEvent) => {
    const start = swipe.current
    const touch = event.changedTouches[0]
    swipe.current = null
    const left = event.touches[0] ?? event.changedTouches[1]
    if (pinch.current && touch && left) {
      const step = pinchStep(pinch.current, apart(touch, left))
      pinch.current = 0
      if (step && ready && (!panel || sidebar)) props.textSize?.(step)
      return
    }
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
    const awake = (event: Event) => revealChrome(event)
    const wheel = (event: WheelEvent) => handleWheel(event)
    const touchStart = (event: TouchEvent) => handleTouchStart(event)
    const touchEnd = (event: TouchEvent) => handleTouchEnd(event)
    const syncFullscreen = () => setFullscreen(document.fullscreenElement === root.current)
    const frames = new Map<HTMLIFrameElement, () => void>()
    function bind(frame: HTMLIFrameElement) {
      let document: Document | null = null
      function clear() {
        document?.removeEventListener('keydown', key, true)
        document?.removeEventListener('pointermove', awake, true)
        document?.removeEventListener('pointerdown', awake, true)
        document?.removeEventListener('focusin', awake, true)
        document?.removeEventListener('wheel', wheel, true)
        document?.removeEventListener('touchstart', touchStart, true)
        document?.removeEventListener('touchend', touchEnd, true)
      }
      function onLoad() {
        clear()
        document = frame.contentDocument
        document?.addEventListener('keydown', key, true)
        document?.addEventListener('pointermove', awake, { passive: true, capture: true })
        document?.addEventListener('pointerdown', awake, { passive: true, capture: true })
        document?.addEventListener('focusin', awake, true)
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
    window.addEventListener('pointermove', awake, { passive: true, capture: true })
    window.addEventListener('pointerdown', awake, { passive: true, capture: true })
    window.addEventListener('focusin', awake, true)
    window.addEventListener('focusout', awake, true)
    element.addEventListener('wheel', wheel, { passive: false })
    element.addEventListener('touchstart', touchStart, { passive: true })
    element.addEventListener('touchend', touchEnd, { passive: true })
    document.addEventListener('fullscreenchange', syncFullscreen)
    const mutations = new MutationObserver(updateFrames)
    mutations.observe(element, { childList: true, subtree: true })
    updateFrames()
    return () => {
      window.removeEventListener('keydown', key, true)
      window.removeEventListener('pointermove', awake, true)
      window.removeEventListener('pointerdown', awake, true)
      window.removeEventListener('focusin', awake, true)
      window.removeEventListener('focusout', awake, true)
      element.removeEventListener('wheel', wheel)
      element.removeEventListener('touchstart', touchStart)
      element.removeEventListener('touchend', touchEnd)
      document.removeEventListener('fullscreenchange', syncFullscreen)
      mutations.disconnect()
      for (const release of frames.values()) release()
    }
  }, [])

  // A numbered page can take several turns, so the place within it is said too. The space at the end
  // makes the words new when even that is the same, or a screen reader says nothing.
  const through = props.wheelTurns ? props.chapterProgress ?? 0 : 0
  const [turned, setTurned] = useState({ page, through, within: false, odd: false })
  if (ready && (turned.page !== page || turned.through !== through)) {
    setTurned({ page, through, within: turned.page === page && through > 0, odd: !turned.odd })
  }

  const displayedPage = Math.max(1, Math.min(total || 1, scrub ?? page))
  function commitSeek() {
    if (scrub === undefined) return
    props.seek(displayedPage)
    setScrub(undefined)
  }

  const printed = scrub === undefined ? props.printed ?? props.printedAt?.(page) : props.printedAt?.(displayedPage)
  const pageText = printed ? `Page ${printed} · ${displayedPage} of ${total}` : `Page ${displayedPage} of ${total}`
  const turnedPrinted = props.printed ?? props.printedAt?.(page)
  const turnedTo = (turnedPrinted ? `Page ${turnedPrinted}, ${page} of ${total}` : `Page ${page} of ${total}`) +
    (turned.within ? `, ${Math.round(turned.through * 100)}% of the chapter${turned.odd ? '\u00a0' : ''}` : '')
  const footerKind = footerShown(props.place, displayedPage, footer)
  const footerStatus = footerText(props.place, displayedPage, scrub === undefined ? props.progress : displayedPage / (total || 1), footer)
  const marked = props.marks?.here.some((mark) => mark.kind === 'bookmark')

  const palette = props.palette
  // The controls stay legible on custom colours that are hard to read, so they can be put right (B3.8).
  const ink = palette && (contrast(palette.ink, palette.bg) < pageColorDefaults.minContrast ? contrastingInk(palette.bg) : palette.ink)
  const paletteStyle = (palette && (desktop
    ? { '--reader-view-bg': palette.bg, '--reader-view-ink': palette.ink }
    : { '--color-bg': palette.bg, '--color-ink': ink })) as CSSProperties | undefined
  // The app's quieter text colour is made for Paper and Night, and is too faint on the pages between them (B15.3).
  const chromeStyle = (palette && ink && !desktop && palette.bg !== readerThemes.paper.bg && palette.bg !== readerThemes.night.bg
    ? { '--color-text-secondary': legibleColor(mixColor(ink, palette.bg, 0.3), ink, [palette.bg]) } : undefined) as CSSProperties | undefined
  const quickSettings = <>
    {props.settings}
    {desktop && <button className={styles.control} type="button"
      onClick={(event) => openDesktopSettings({ reading: true, trigger: event.currentTarget, fallback: settingsButton.current })}>
      Open Reading settings…
    </button>}
  </>
  return <main className={styles.shell} ref={root} data-sidebar={sidebar || undefined}
    data-chrome={hidden ? 'idle' : undefined}
    data-theme={!desktop && palette ? (palette.isDark ? 'paper-night' : 'paper') : undefined}
    style={paletteStyle}>
    <header className={styles.readerHeader} data-reader-chrome="" style={chromeStyle}>
      <div className={styles.readerLeading}>
        <a href={props.back} className={styles.back} aria-label={`Back to ${props.backLabel ?? 'book details'}`}>‹ <span>{props.backLabel ?? 'Book details'}</span></a>
        {bookSidebar && <button type="button" className={styles.control} ref={bookSidebarButton}
          aria-expanded={bookSidebarOpen} aria-controls={bookSidebarOpen ? 'book-sidebar' : undefined}
          onClick={() => toggleBookSidebar(!bookSidebarOpen)}>Sidebar</button>}
      </div>
      <h1 ref={heading} tabIndex={-1}>{props.title}</h1>
      <div className={styles.controls}>
        {hasContents && <button type="button" className={styles.control} onClick={() => changePanel('contents')}
          aria-expanded={panel === 'contents'} title="Contents (T)">Contents</button>}
        {notes && !bookSidebar && <button type="button" className={styles.control} onClick={() => changePanel('notes')}
          aria-expanded={panel === 'notes'} title="Notes (N)">Notes</button>}
        {props.search && <button type="button" className={styles.control} onClick={(event) => openReaderDialog('search', event.currentTarget)}
          aria-expanded={panel === 'search'} title="Search in book">Search</button>}
        {props.pageText && <button type="button" className={styles.control} title="Page text (S)"
          aria-expanded={panel === 'text'} onClick={(event) => openReaderDialog('text', event.currentTarget)}>Page text</button>}
        {props.extraControls}
        {props.aloud && <button type="button" className={styles.control} aria-label="Read aloud" title="Read aloud (R)"
          disabled={!ready} aria-pressed={props.aloud.on} onClick={props.aloud.toggle}><SpeakerIcon /></button>}
        {props.marks && <button type="button" className={styles.control} aria-label="Bookmarks" title="Bookmarks (B)"
          disabled={!ready} aria-expanded={bookSidebar ? bookSidebarOpen && bookTab === 'Bookmarks' : panel === 'marks'}
          aria-controls={bookSidebar && bookSidebarOpen ? 'book-sidebar' : undefined}
          onClick={(event) => openMarks(event.currentTarget)}>
          <svg className={styles.bookmarkIcon} width="15" height="16" viewBox="0 0 15 16" aria-hidden="true">
            <path d="M3 2h9v12l-4.5-3-4.5 3z" fill={marked ? 'currentColor' : 'none'} stroke="currentColor" strokeWidth="1.5" strokeLinejoin="round" />
          </svg>
        </button>}
        <button type="button" className={styles.control} aria-label="Reading settings" ref={settingsButton}
          aria-expanded={panel === 'settings'} aria-controls={sidebar ? 'reading-settings' : undefined}
          title="Reading settings (A)" onClick={() => changePanel('settings')}>Aa</button>
        {document.fullscreenEnabled && <button type="button" className={styles.control}
          aria-label={fullscreen ? 'Exit fullscreen' : 'Fullscreen'}
          title="Fullscreen (F)" onClick={() => { void toggleFullscreen() }}><FullscreenIcon exit={fullscreen} /></button>}
      </div>
    </header>
    <div className={styles.readingRow} data-book-sidebar-open={Boolean(bookSidebar && bookSidebarOpen) || undefined}>
    {bookSidebar && bookSidebarOpen && <BookSidebar content={bookSidebar} tab={bookTab} setTab={setBookTab}
      current={page} total={total} seek={props.seek} legacyNotes={notes ? () => openReaderDialog('notes') : undefined}
      marks={props.marks} afterMark={afterMark} sent={`${noteRequested}-${quoteSaved}`} close={() => toggleBookSidebar(false)} />}
    <div className={styles.surface} ref={surface} data-reader-surface="">
      {children}
      {!desktop && props.warmth && <div className={styles.warmthWash} data-warmth="" style={{ background: props.warmth }} aria-hidden="true" />}
      {ready && <>
        <button type="button" className={`${styles.edge} ${styles.left}`}
          aria-label={rtl ? 'Next page' : 'Previous page'} onClick={() => turnFromSide(rtl ? 1 : -1)}>‹</button>
        <button type="button" className={`${styles.edge} ${styles.right}`}
          aria-label={rtl ? 'Previous page' : 'Next page'} onClick={() => turnFromSide(rtl ? -1 : 1)}>›</button>
      </>}
      {ready && props.autoScroll}
      {ready && props.marks && <MarkCorner here={props.marks.here} open={() => openMarks()} />}
      {notice && <div className={styles.readerNotice}>{notice}</div>}
    </div>
    </div>
    <footer className={styles.footer} data-reader-chrome="" style={chromeStyle}>
      {props.selection}
      {props.aloud?.bar}
      <span className="visually-hidden" role="status">{props.announcement}</span>
      {/* A page turn in words, said wherever the focus is (B15.3). The scrubber says its own value. */}
      <span className="visually-hidden" role="status" data-page-announcement="">{!ready || total <= 0 ? 'Opening book…' : turnedTo}</span>
      {scrub !== undefined && props.seekPreview && <div className={styles.preview} aria-hidden="true">{props.seekPreview(displayedPage)}</div>}
      <input className={styles.scrubber} type="range" dir="ltr" min="1" max={total || 1}
        disabled={!ready || total <= 1} value={displayedPage} aria-label="Go to page"
        aria-valuetext={ready ? pageText : undefined}
        style={{ '--seek-progress': `${total > 1 ? (displayedPage - 1) * 100 / (total - 1) : 0}%` } as CSSProperties}
        onChange={(event) => setScrub(Number(event.target.value))}
        onPointerUp={commitSeek} onKeyUp={commitSeek} onBlur={commitSeek}
        onPointerCancel={() => setScrub(undefined)} />
      <div className={styles.pageNumber}>
        {!ready || total <= 0 ? <span>Opening book…</span>
          : footerKind !== 'none' ? <button type="button" className={styles.pageJumpButton} title="Go to page (G)"
            onClick={(event) => openReaderDialog('page', event.currentTarget)}
            aria-label={`Go to page, current page ${printed ? `${printed}, ` : ''}${displayedPage} of ${total}`}>{pageText}</button>
            : <span />}
        {ready && props.jumpBack && <button type="button" className={styles.jumpBack} title="Back (Backspace)"
          onClick={props.jumpBack.go}>↩ {props.jumpBack.label}</button>}
        {ready && total > 0 && <button type="button" className={styles.footerStatus} title="Change what this shows"
          aria-label={footerStatus ? `${footerStatus}. Change what the footer shows` : 'Show the page and what is left'}
          onClick={() => {
            const next = nextFooter(props.place, displayedPage, footer)
            setFooter(next)
            saveFooter(next)
          }}>{footerStatus}</button>}
        {hasOpenResults && <a href={`/#${OPENED_ANCHOR}`} className={styles.back}>Opened files</a>}
      </div>
    </footer>
    {sidebar && <aside id="reading-settings" className={styles.sidebar} ref={sidebarRef} tabIndex={-1}
      aria-labelledby="reading-settings-title">
      <div className={styles.sidebarHeader}>
        <h2 id="reading-settings-title" className="t-section-title">Reading settings</h2>
        <button type="button" className={styles.doneButton} onClick={closeSettings}>Done</button>
      </div>
      {quickSettings}
    </aside>}
    {panel === 'settings' && !wide && <ReaderDialog title="Reading settings" preview close={() => setPanel(undefined)}>{quickSettings}</ReaderDialog>}
    {panel === 'page' && <GoToPage current={props.goTo ? printed?.split('–')[0] ?? '' : String(page)}
      pages={{ labels: props.goTo?.labels ?? [], pages: total }} close={closeReaderDialog}
      go={(found) => { if ('page' in found) props.seek(found.page); else props.goTo?.go(found.index) }} />}
    {panel === 'marks' && props.marks && <ReaderDialog title="Bookmarks and page notes" close={closeReaderDialog}>
      <MarksPanel marks={props.marks} notes afterJump={closeReaderDialog} />
    </ReaderDialog>}
    {panel === 'contents' && hasContents && <ReaderDialog title="Contents" close={() => setPanel(undefined)}>
      {props.contentsPanel ? props.contentsPanel(() => setPanel(undefined)) : contents && <ContentsList chapters={contents.chapters} page={page} book={props.place} printed={props.printedAt}
        render={(chapter) => <button type="button" onClick={() => {
          setPanel(undefined)
          contents.jump(chapter)
        }}>{chapter.title}</button>} />}
    </ReaderDialog>}
    {panel === 'search' && props.search && <ReaderDialog title="Search in book" initialFocus="input[type=search]" close={() => setPanel(undefined)}>
      {props.search(() => setPanel(undefined))}
    </ReaderDialog>}
    {panel === 'text' && props.pageText && <ReaderDialog title="Page text" wide close={closeReaderDialog}>{props.pageText}</ReaderDialog>}
    {panel === 'notes' && notes && <ReaderDialog title="Notes and highlights" close={closeReaderDialog}>
      {notes(closeReaderDialog)}
    </ReaderDialog>}
    <EInkRefresh page={page} />
  </main>
}
