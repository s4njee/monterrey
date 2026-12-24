import { useEffect, useState } from 'react'
import { detailHref, openedIn, type BookDetail, type ReadingLocator, type User } from '../api'
import { BrowserProgress, type Resume } from './progress'
import { ReadingSession } from './session'
import { desktop } from '../platform'
import { onDemand } from '../onDemand'
import { ReadingPreferencesProvider } from './ReadingPreferences'
import { useReadingPreferences } from './readingPreferencesContext'
import { eInkLook, useEInk } from '../eInk'
import { bookInEffect, useBookSettings } from './bookSettings'
import { flushReadingSpeed, useScheduleClock, type ChosenSettings } from './readingSettings'
import { usePageThemeOverride } from './usePageThemeOverride'
import { changePresentation, resetPresentation, usePresentation } from './usePresentation'
import { resolveTypography } from './typography'
import { useLocalFonts } from './localFonts'
import type { ReaderStart } from './types'
import styles from './reader.module.css'

const opening = <p className={styles.readerOpening} role="status">Opening book…</p>
const EpubReader = onDemand(() => import('./EpubReader').then((m) => m.default), opening)
const ComicReader = onDemand(() => import('./ComicReader').then((m) => m.default), opening) // comics and PDFs

function searchLocator(format: string): ReadingLocator | undefined {
  const value = new URLSearchParams(location.hash.slice(1)).get('loc')
  if (!value || value.length > 8192 || (format !== 'epub' && format !== 'pdf')) return
  try {
    const target = JSON.parse(value) as ReadingLocator
    if (!target || typeof target.href !== 'string' || !target.href || target.href.length > 2048) return
    const { position, progression, totalProgression } = target.locations ?? {}
    if (!Number.isSafeInteger(position) || (position ?? 0) < 1) return
    const percent = (p: unknown) => typeof p === 'number' && p >= 0 && p <= 1 ? p : undefined
    if (format === 'pdf' && target.href !== 'publication.pdf') return
    const locator: ReadingLocator = { href: target.href, type: format === 'pdf' ? 'application/pdf' : 'application/xhtml+xml',
      locations: { position, progression: percent(progression), totalProgression: percent(totalProgression) } }
    const { before, highlight, after } = target.text ?? {}
    if (format === 'epub' && typeof highlight === 'string' && highlight) locator.text = {
      before: typeof before === 'string' ? before.slice(-240) : undefined,
      highlight: highlight.slice(0, 512), after: typeof after === 'string' ? after.slice(0, 240) : undefined,
    }
    return locator
  } catch { return }
}

function startOptions(format: string): ReaderStart {
  const query = new URLSearchParams(location.search)
  const page = Number(query.get('page'))
  return {
    chapter: query.get('chapter') || undefined,
    page: Number.isSafeInteger(page) && page > 0 ? page : undefined,
    restart: query.get('restart') === '1',
    notes: query.get('notes') === '1',
    locator: searchLocator(format),
  }
}

type Props = {
  book: BookDetail
  user: User
  appDark: boolean
}

export default function BookReader(props: Props) {
  if (desktop) return <ActiveReader {...props} />
  return <ReadingPreferencesProvider key={props.user.id} user={props.user.id}>
    <ActiveReader {...props} />
  </ReadingPreferencesProvider>
}

function ActiveReader({ book, user, appDark }: Props) {
  const [start] = useState(() => startOptions(book.format))
  const [state, setState] = useState<{ progress: BrowserProgress; resume: Resume }>()
  const [error, setError] = useState('')
  const [revision, setRevision] = useState(0)
  const back = book.stream?.back ?? detailHref(book.id, openedIn())
  const { settings, update, reset, isDefault, chosen } = useReadingPreferences()
  const pageTheme = usePageThemeOverride(book.id)
  const presentation = usePresentation()
  const managed = useLocalFonts()
  const own = Object.hasOwn(presentation.books, book.id) ? presentation.books[book.id] : {}
  const forBook = useBookSettings(user.id, book.id)
  // A schedule sets the page colour and warmth by time of day (B3.8).
  const now = useScheduleClock(settings.themeSchedule)
  const chosenReading = forBook.own ? bookInEffect(settings, forBook.own, now) : !desktop ? settings : {
    ...settings, pageTheme: pageTheme.override ?? own.pageTheme ?? presentation.defaults.pageTheme ?? settings.pageTheme,
    warmth: own.warmth ?? presentation.defaults.warmth ?? settings.warmth,
  }
  const onEInk = useEInk().on
  const reading = onEInk ? { ...chosenReading, ...eInkLook } : bookInEffect(chosenReading, forBook.own, now)

  function setReading(change: ChosenSettings) {
    const { pageTheme: colour, warmth, ...rest } = change
    if (!desktop) {
      if (!forBook.own) { update(change); return }
      // The schedule is the reader's: a book's own page colour comes before it.
      const { themeSchedule, ...own } = change
      if ('themeSchedule' in change) update({ themeSchedule })
      if (Object.keys(own).length > 0) forBook.update(own)
    } else {
      if (colour !== undefined) pageTheme.choose(colour)
      if (warmth !== undefined) changePresentation(book.id, { warmth })
      if (Object.keys(rest).length > 0) update(rest)
    }
  }

  // Beside the place, not after it.
  useEffect(() => { void (book.format === 'epub' ? EpubReader : ComicReader).load().catch(() => {}) }, [book.format])

  useEffect(() => {
    const hidden = () => { if (document.hidden) flushReadingSpeed() }
    document.addEventListener('visibilitychange', hidden)
    window.addEventListener('pagehide', flushReadingSpeed)
    return () => {
      flushReadingSpeed()
      document.removeEventListener('visibilitychange', hidden)
      window.removeEventListener('pagehide', flushReadingSpeed)
    }
  }, [])

  useEffect(() => {
    const controller = new AbortController()
    const progress = new BrowserProgress(user.id, book.id, start.restart)
    const session = new ReadingSession(user.id, book.id)
    progress.turned = (page) => session.turn(page)
    const explicit = Boolean(start.chapter || start.page || start.restart || start.locator)
    function onVisibility() {
      if (document.hidden) { progress.flush(); session.leave() } else session.back()
    }
    window.addEventListener('pagehide', session.leave)
    window.addEventListener('pageshow', session.back)
    document.addEventListener('visibilitychange', onVisibility)
    window.addEventListener('pagehide', progress.flush)
    window.addEventListener('online', progress.flush)
    progress.open(book.pageCount, explicit, controller.signal).then((resume) => {
      if (!controller.signal.aborted) setState({ progress, resume })
    }).catch((e) => {
      if (!controller.signal.aborted) setError((e as Error).message)
    })
    return () => {
      controller.abort()
      progress.close()
      session.leave()
      window.removeEventListener('pagehide', session.leave)
      window.removeEventListener('pageshow', session.back)
      document.removeEventListener('visibilitychange', onVisibility)
      window.removeEventListener('pagehide', progress.flush)
      window.removeEventListener('online', progress.flush)
    }
  }, [book.id, book.pageCount, revision, start, user.id])

  if (error || !state) return <main className={styles.readerOpening}>
    <a href={back}>‹ {book.stream?.name ?? 'Book details'}</a>
    {error ? <>
      <p role="alert">{error}</p>
      <button type="button" className={styles.control} onClick={() => {
        setError('')
        setRevision((n) => n + 1)
      }}>Retry</button>
    </> : <p role="status">Opening book…</p>}
  </main>

  function resolve(jumped: boolean) {
    if (!state) return
    const { progress, resume } = state
    if (jumped && resume.offer) progress.jumpTo(resume.offer)
    else progress.stay()
    setState({ progress, resume: { initial: resume.initial } })
  }

  const reader = {
    isAdmin: user.isAdmin, book, back, start, reading, chosenReading, setReading, appDark, progress: state.progress,
    resetReading: () => {
      if (desktop) { pageTheme.choose(); resetPresentation(book.id) } else if (forBook.own) forBook.reset()
      else reset()
    },
    readingIsDefault: desktop ? !Object.keys(own).length && pageTheme.override === undefined
      : forBook.own ? !Object.keys(forBook.own).length : isDefault,
    readingChosen: desktop ? Object.keys(own).length + (pageTheme.override === undefined ? 0 : 1)
      : forBook.own ? Object.keys(forBook.own).length : chosen,
    bookOnly: desktop ? undefined : { on: !!forBook.own, change: forBook.keep },
    pageThemeScope: desktop ? {
      overridden: pageTheme.override !== undefined || own.pageTheme !== undefined,
      reset: () => { pageTheme.choose(); changePresentation(book.id, { pageTheme: null }) },
    } : undefined,
    typography: desktop ? {
      type: resolveTypography(settings, presentation.defaults, own), saved: own, managed,
      change: (patch: Parameters<typeof changePresentation>[1]) => changePresentation(book.id, patch),
    } : undefined,
    applyReadingPreset: desktop ? (patch: Parameters<typeof changePresentation>[1]) => {
      if (patch.pageTheme !== undefined) pageTheme.choose()
      changePresentation(book.id, patch)
    } : undefined,
    initial: book.format === 'pdf' ? start.locator ?? state.resume.initial : state.resume.initial, offer: state.resume.offer, resolve,
  }
  return book.format === 'epub' ? <EpubReader reader={reader} /> : <ComicReader {...reader} />
}
