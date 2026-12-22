import { useEffect, useState, type RefObject } from 'react'
import { api, errorMessage } from '../api'
import { MangaUpscaleQueue, type UpscaleSnapshot } from './mangaUpscaleQueue'
import { cropStyle, type Crop } from './comicEdges'
import { ReaderDialog } from './ReaderDialog'
import styles from './reader.module.css'

const statusPath = '/api/local/upscale'
const installPath = statusPath + '/install'
const pagePath = statusPath + '/page'

type Model = {
  supported: boolean
  installed: boolean
  downloading: boolean
  receivedBytes: number
  totalBytes: number
  error: string | null
}
const mb = (bytes: number) => `${(bytes / 1_000_000).toFixed(1)} MB`
const preference = (id: string) => `monterrey.comic.waifu2x.${id}`

function savedMode(id: string) {
  try { return localStorage.getItem(preference(id)) === 'on' } catch { return false }
}

async function enhancePage(bookId: string, page: number, signal: AbortSignal) {
  signal.throwIfAborted()
  const token = Array.from(crypto.getRandomValues(new Uint8Array(16)), byte => byte.toString(16).padStart(2, '0')).join('')
  const cancel = () => { void api('DELETE', pagePath, { token }, { keepalive: true }).catch(() => {}) }
  signal.addEventListener('abort', cancel, { once: true })
  let url: string | undefined
  try {
    const response = await fetch(pagePath, {
      method: 'POST', signal, credentials: 'same-origin',
      headers: { 'X-Monterrey-CSRF': '1', 'Content-Type': 'application/json' },
      body: JSON.stringify({ bookId, page, token }),
    })
    if (!response.ok) throw new Error(errorMessage(response.status, await response.json().catch(() => undefined), response.statusText))
    const blob = await response.blob()
    signal.throwIfAborted()
    url = URL.createObjectURL(blob)
    const image = new Image()
    image.src = url
    await image.decode()
    signal.throwIfAborted()
    return url
  } catch (e) {
    if (url) URL.revokeObjectURL(url)
    throw e
  } finally {
    signal.removeEventListener('abort', cancel)
  }
}

export function useMangaUpscale(bookId: string | undefined, index: number, next: number | undefined, ready: boolean,
  viewport: RefObject<HTMLDivElement | null>) {
  const [choice, setChoice] = useState(() => ({ id: bookId, enabled: !!bookId && savedMode(bookId) }))
  const [model, setModel] = useState<Model>()
  const [modal, showModal] = useState(false)
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  const [result, setResult] = useState<UpscaleSnapshot>()
  const [queue] = useState(() => new MangaUpscaleQueue(enhancePage, url => URL.revokeObjectURL(url), setResult))
  const enabled = !!bookId && (choice.id === bookId ? choice.enabled : savedMode(bookId))

  function choose(value: boolean) {
    if (!bookId) return
    setChoice({ id: bookId, enabled: value })
    try {
      if (value) localStorage.setItem(preference(bookId), 'on')
      else localStorage.removeItem(preference(bookId))
    } catch { /* session-only preference */ }
  }

  useEffect(() => {
    if (!bookId) return
    const controller = new AbortController()
    void api<Model>('GET', statusPath, undefined, { signal: controller.signal })
      .then(state => { if (!controller.signal.aborted) setModel(state) })
      .catch(() => { if (!controller.signal.aborted) setError('Could not check the Waifu2x download.') })
    return () => controller.abort()
  }, [bookId])

  const downloading = !!model?.downloading
  useEffect(() => {
    if (!downloading) return
    const controller = new AbortController()
    let timer: number | undefined
    const poll = async () => {
      try {
        const state = await api<Model>('GET', statusPath, undefined, { signal: controller.signal })
        if (controller.signal.aborted) return
        setModel(state)
        if (!state.downloading) return
      } catch { /* a transient status failure does not stop the native download */ }
      if (!controller.signal.aborted) timer = window.setTimeout(poll, 300)
    }
    timer = window.setTimeout(poll, 150)
    return () => { controller.abort(); window.clearTimeout(timer) }
  }, [downloading])

  useEffect(() => {
    if (!modal || !model?.installed || !bookId) return
    setChoice({ id: bookId, enabled: true })
    try { localStorage.setItem(preference(bookId), 'on') } catch { /* session-only preference */ }
    showModal(false)
  }, [modal, model?.installed, bookId])

  const activeBook = enabled && model?.installed && ready ? bookId : undefined
  const current = activeBook && result?.bookId === activeBook ? result.pages.get(index) : undefined
  const ahead = activeBook && result?.bookId === activeBook && next !== undefined ? result.pages.get(next) : undefined
  useEffect(() => () => queue.clear(), [queue])
  useEffect(() => { queue.target(activeBook, index, next) }, [activeBook, index, next, queue])

  useEffect(() => {
    const root = viewport.current
    if (!activeBook || !root) return
    let frame: number | undefined
    // On a cold page, let the original paint before starting inference. A
    // prefetched result can be displayed without waiting on the original.
    const check = () => {
      const original = root.querySelector<HTMLImageElement>(`[data-comic-page="${index + 1}"] img[data-comic-original]`)
      if (frame !== undefined || !original?.complete || !original.naturalWidth) return
      frame = requestAnimationFrame(() => { frame = requestAnimationFrame(() => queue.originalPainted(activeBook, index)) })
    }
    const observer = new MutationObserver(check)
    observer.observe(root, { subtree: true, childList: true, attributes: true, attributeFilter: ['src'] })
    root.addEventListener('load', check, true)
    check()
    return () => {
      observer.disconnect()
      root.removeEventListener('load', check, true)
      if (frame !== undefined) cancelAnimationFrame(frame)
    }
  }, [activeBook, index, viewport, queue])

  function openDownload() {
    if (model?.installed) { choose(true); return }
    setError('')
    showModal(true)
    void api<Model>('GET', statusPath).then(setModel)
      .catch(() => setError('Could not check the Waifu2x download.'))
  }

  async function download(stop = false) {
    if (busy) return
    setError('')
    setBusy(true)
    try { setModel(await api<Model>(stop ? 'DELETE' : 'POST', installPath)) }
    catch (e) { setError(e instanceof Error ? e.message : 'The model download failed.') }
    finally { setBusy(false) }
  }

  function dismiss() { if (!busy) showModal(false) }
  const on = !!(enabled && model?.installed)

  return {
    url: current?.state === 'ready' ? current.url : undefined,
    settings: bookId && <div className={styles.mangaUpscale}>
      <div className={styles.option}>
        <span>AI Upscale</span>
        <button type="button" role="switch" aria-label="Waifu2x 2×" aria-checked={on} data-setting="ai-upscale"
          className={styles.control} disabled={model?.supported === false}
          onClick={() => { if (on) { queue.clear(); choose(false) } else openDownload() }}>
          {on ? 'On · Waifu2x 2×' : 'Off · Original'}
        </button>
      </div>
      {model?.supported === false ? <p>Waifu2x isn’t available on this desktop architecture.</p>
        : <p>Enhances this page, then prepares the next. Works offline after downloading. Denoising off.</p>}
      {model?.supported && !model.installed && <button type="button" className={styles.control}
        onClick={openDownload}>{downloading ? 'View model download' : 'Download Waifu2x weights'}</button>}
      {current?.state === 'processing' && <p role="status">Upscaling this page…</p>}
      {current?.state === 'ready' && <p role="status">Showing Waifu2x 2×.
        {next !== undefined && ahead?.state === 'processing' && ` Preparing page ${next + 1}…`}
        {next !== undefined && ahead?.state === 'ready' && ` Page ${next + 1} is ready.`}
      </p>}
      {current?.state === 'error' && <>
        <p role="status">{current.message} Showing the original.</p>
        <button type="button" className={styles.control} onClick={() => queue.retryCurrent()}>Retry upscaling</button>
      </>}
    </div>,
    dialog: !!(bookId && modal) && <ReaderDialog title="Download Waifu2x weights" close={dismiss}>
      <div className={styles.mangaDownload}>
        <p>Monterrey downloads the Waifu2x engine and its CUNet 2× weights from the upstream GitHub release and verifies the package before installing it on this device.</p>
        <p>Once the current page is enhanced, Monterrey prepares the next one. No pages are uploaded, and your comic stays unchanged.</p>
        <p>{model?.totalBytes ? `Download size: ${mb(model.totalBytes)}.` : model?.supported === false ? 'This desktop is unsupported.' : 'Checking download size…'}</p>
        {downloading && <>
          <progress aria-label="Waifu2x download progress" value={model?.receivedBytes} max={model?.totalBytes} />
          <p role="status">{model?.receivedBytes === model?.totalBytes ? 'Verifying and installing…' : `Downloaded ${mb(model?.receivedBytes ?? 0)}`}</p>
        </>}
        {(error || model?.error) && <p role="alert">{error || model?.error}</p>}
        <div className={styles.zoomButtons}>
          {downloading
            ? <button type="button" className={styles.control} disabled={busy} onClick={() => { void download(true) }}>Cancel download</button>
            : <button type="button" className={styles.control} disabled={busy || !model?.supported}
              onClick={() => { void download() }}>{error || model?.error ? 'Retry download' : 'Download and enable'}</button>}
          <button type="button" className={styles.control} disabled={busy} onClick={dismiss}>{downloading ? 'Hide' : 'Not now'}</button>
        </div>
      </div>
    </ReaderDialog>,
  }
}

export function UpscaledComicImage({ url, crop }: { url?: string; crop?: Crop }) {
  const trim = cropStyle(crop)
  return url && <img src={url} alt="" aria-hidden="true" draggable={false} className={styles.comicUpscaled} data-comic-upscaled=""
    style={trim && { ...trim, right: 'auto', bottom: 'auto' }} />
}
