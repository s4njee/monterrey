import { lazy, Suspense, useEffect, useState } from 'react'
import { detailHref, type BookDetail, type User } from '../api'
import type { ThemeChoice } from '../theme'
import { BrowserProgress, type Resume } from './progress'
import { flushReadingSpeed, useReadingSettings } from './readingSettings'
import type { ReaderStart } from './types'
import styles from './reader.module.css'

const EpubReader = lazy(() => import('./EpubReader'))
const ComicReader = lazy(() => import('./ComicReader')) // comics and PDFs

function startOptions(): ReaderStart {
  const query = new URLSearchParams(location.search)
  const page = Number(query.get('page'))
  return {
    chapter: query.get('chapter') || undefined,
    page: Number.isSafeInteger(page) && page > 0 ? page : undefined,
    restart: query.get('restart') === '1',
    notes: query.get('notes') === '1',
  }
}

export default function BookReader({ book, user, theme, setTheme }: {
  book: BookDetail
  user: User
  theme: ThemeChoice
  setTheme: (theme: ThemeChoice) => void
}) {
  const [start] = useState(startOptions)
  const [state, setState] = useState<{ progress: BrowserProgress; resume: Resume }>()
  const [error, setError] = useState('')
  const [revision, setRevision] = useState(0)
  const back = detailHref(book.id)
  const { settings: reading, update: setReading, reset: resetReading, isDefault: readingIsDefault } = useReadingSettings(user.id)
  const appDark = useAppDark(theme)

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
    const progress = new BrowserProgress(user.id, book.id)
    const explicit = Boolean(start.chapter || start.page || start.restart)
    function onVisibility() {
      if (document.hidden) progress.flush()
    }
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
      document.removeEventListener('visibilitychange', onVisibility)
      window.removeEventListener('pagehide', progress.flush)
      window.removeEventListener('online', progress.flush)
    }
  }, [book.id, book.pageCount, revision, start, user.id])

  if (error || !state) return <main className={styles.readerOpening}>
    <a href={back}>‹ Book details</a>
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
    book, back, start, theme, setTheme, reading, setReading, resetReading, readingIsDefault, appDark, progress: state.progress,
    initial: state.resume.initial, offer: state.resume.offer, resolve,
  }
  return <Suspense fallback={<p className={styles.readerOpening} role="status">Opening book…</p>}>
    {book.format === 'epub' ? <EpubReader reader={reader} /> : <ComicReader {...reader} />}
  </Suspense>
}

/** Whether the app theme is dark right now (explicit choice, or the OS for System). */
function useAppDark(theme: ThemeChoice) {
  const [systemDark, setSystemDark] = useState(() => matchMedia('(prefers-color-scheme: dark)').matches)
  useEffect(() => {
    const media = matchMedia('(prefers-color-scheme: dark)')
    const change = () => setSystemDark(media.matches)
    media.addEventListener('change', change)
    return () => media.removeEventListener('change', change)
  }, [])
  return theme === 'paper-night' || (theme === 'system' && systemDark)
}
