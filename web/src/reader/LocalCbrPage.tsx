// Local CBR pages wait on a shared, cancellable extraction rather than a
// blocking image request. A reader can leave a page without stopping the job.
import { useEffect, useState } from 'react'
import { api } from '../api'
import { comicImageURL, pageAspect, pageFailure, pageFormat, rotatedStyle, type ComicPage } from './comicPages'
import { ComicPageImage } from './ComicPageImage'
import { UpscaledComicImage } from './mangaUpscale'
import styles from './reader.module.css'

type Status = {
  state: 'extracting' | 'cancelling' | 'cancelled' | 'ready' | 'failed'
  attempt: number
  extracted: number
  total: number
  message?: string
}

export function LocalCbrPage({ id, page, width, lazy, format = 'CBR', enhanced }: {
  id: string
  page: ComicPage
  width: number
  lazy: boolean
  format?: string
  enhanced?: string
}) {
  const path = `/api/local/cbr/${encodeURIComponent(id)}/${page.index}`
  const [status, setStatus] = useState<Status>()
  const [failure, setFailure] = useState('')
  const [imageError, setImageError] = useState('')
  const [revision, setRevision] = useState(0)
  const [busy, setBusy] = useState(false)
  const label = `page ${page.index + 1}`
  const url = `${comicImageURL(page, width)}&extraction=${status?.attempt ?? 0}${revision ? `&refresh=${revision}` : ''}`

  useEffect(() => {
    if (lazy || busy) return
    const controller = new AbortController()
    let pending: number | undefined
    async function poll() {
      try {
        const current = await api<Status>('GET', path, undefined, { signal: controller.signal })
        if (controller.signal.aborted) return
        setStatus(current)
        setFailure('')
        if (current.state === 'extracting' || current.state === 'cancelling')
          pending = window.setTimeout(poll, 250)
      } catch (error) {
        if (!controller.signal.aborted) setFailure((error as Error).message)
      }
    }
    void poll()
    return () => {
      controller.abort()
      window.clearTimeout(pending)
    }
  }, [busy, lazy, path, revision])

  useEffect(() => {
    if (busy || imageError !== url || status?.state !== 'ready') return
    const controller = new AbortController()
    // Cache pressure can evict a CBR between the ready poll and the image
    // request. Follow the replacement extraction instead of asking for a retry.
    void api<Status>('GET', path, undefined, { signal: controller.signal }).then((current) => {
      if (controller.signal.aborted || (current.state === 'ready' && current.attempt === status.attempt)) return
      setStatus(current)
      setImageError('')
      setRevision((n) => n + 1)
    }).catch(() => {})
    return () => controller.abort()
  }, [busy, imageError, path, status, url])

  async function command(action: 'cancel' | 'retry') {
    if (busy) return
    const attempt = status?.attempt
    setFailure('')
    setImageError('')
    if (attempt === undefined) {
      setRevision((n) => n + 1)
      return
    }
    setBusy(true)
    try {
      setStatus(await api<Status>('POST', path, { action, attempt }))
      if (action === 'retry') {
        setRevision((n) => n + 1)
        dispatchEvent(new Event('monterrey:comic-extraction'))
      }
    } catch (error) {
      setFailure((error as Error).message)
    } finally {
      setBusy(false)
    }
  }

  const message = failure || (imageError === url ? pageFormat(page.href) ? pageFailure(page.href)
    : `Could not display ${label}. Retry or open an intact copy of the ${format}.` : '') ||
    (status?.state === 'failed' ? status.message || `Could not extract ${label}.` : '')
  return <div className={styles.comicPage} data-comic-page={page.index + 1} style={{ width, aspectRatio: pageAspect(page) }}>
    {message ? <div className={styles.comicPageError} onClick={(event) => event.stopPropagation()}
      onPointerDown={(event) => event.stopPropagation()}>
      <p role="alert">{message}</p>
      <button className={styles.control} type="button" disabled={busy}
        onClick={() => { void command('retry') }}>Retry {label}</button>
    </div> : status?.state === 'ready'
      ? <div className={styles.comicPicture} style={rotatedStyle(page, width)}>
        <ComicPageImage url={url} href={page.href} alt={`Comic ${label}`} lazy={lazy} onError={() => setImageError(url)}
          crop={page.crop} />
        <UpscaledComicImage url={enhanced} crop={page.crop} />
      </div>
      : (!lazy || status) && <div className={styles.comicPageError} onClick={(event) => event.stopPropagation()}
        onPointerDown={(event) => event.stopPropagation()}>
        {status?.state === 'cancelled' ? <>
          <p role="status">Extraction cancelled.</p>
          <button className={styles.control} type="button" disabled={busy}
            onClick={() => { void command('retry') }}>Retry {label}</button>
        </> : <>
          <p role="status">{status?.state === 'cancelling' ? 'Cancelling extraction…' : `Extracting ${label}…`}</p>
          {status && <>
            <progress aria-label={`${format} extraction progress`} value={status.extracted} max={status.total} />
            <p>{status.extracted} of {status.total} pages extracted</p>
          </>}
          {status?.state === 'extracting' && <button className={styles.control} type="button" disabled={busy}
            onClick={() => { void command('cancel') }}>Cancel extraction</button>}
        </>}
      </div>}
  </div>
}
