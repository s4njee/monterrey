import { api, ApiError } from './api'
import type { PdfJob, pdfInspector } from './reader/pdfInspector'

const path = '/api/local/pdf'

export function retryLocalPdf(id: string) {
  return api<{ id: string }>('POST', `${path}/${encodeURIComponent(id)}/retry`)
}

/** The core leases one inspection across all desktop windows. */
export function startPdfIndex(onError: (message: string) => void) {
  const controller = new AbortController()
  const signal = controller.signal
  let running = false
  let requested = false
  let timer: number | undefined
  let active: PdfJob | undefined
  const release = (job: PdfJob) => api('POST', `${path}/release`, { token: job.token }, { keepalive: true }).catch(() => {})

  async function drain() {
    running = true
    let inspector: ReturnType<typeof pdfInspector> | undefined
    try {
      while (!signal.aborted) {
        requested = false
        const prefer = /^\/(?:read|books)\/([a-zA-Z0-9_-]+)$/.exec(location.pathname)?.[1]
        const claim = await api<PdfJob | { busy: true } | undefined>('POST', `${path}/claim`, { prefer })
        if (!claim) return
        if ('busy' in claim) {
          if (!signal.aborted) timer = window.setTimeout(wake, 750)
          return
        }
        active = claim
        const heartbeat = window.setInterval(() => {
          void api('POST', `${path}/renew`, { token: claim.token }).catch(() => {})
        }, 30_000)
        try {
          signal.throwIfAborted()
          inspector ??= (await import('./reader/pdfInspector')).pdfInspector()
          const result = await inspector.inspect(claim, signal)
          signal.throwIfAborted()
          await api('POST', `${path}/complete`, { token: claim.token, result })
          active = undefined
        } catch (error) {
          if (!(error instanceof ApiError && error.status === 409)) throw error
        } finally {
          clearInterval(heartbeat)
          if (active) await release(active)
          active = undefined
        }
      }
    } catch (error) {
      if (!signal.aborted) onError(error instanceof Error ? error.message : 'Could not inspect the PDF library.')
    } finally {
      inspector?.close()
      running = false
      if (requested && !signal.aborted) wake()
    }
  }

  function wake() {
    clearTimeout(timer)
    if (signal.aborted) return
    if (running) requested = true
    else void drain()
  }
  function stop() {
    controller.abort()
    clearTimeout(timer)
    if (active) void release(active)
    removeEventListener('monterrey:library-changed', wake)
    removeEventListener('monterrey:text-search', wake)
    removeEventListener('popstate', wake)
    removeEventListener('pagehide', leave)
  }
  function leave(event: PageTransitionEvent) {
    if (!event.persisted) stop()
  }
  addEventListener('monterrey:library-changed', wake)
  addEventListener('monterrey:text-search', wake)
  addEventListener('popstate', wake)
  addEventListener('pagehide', leave)
  wake()
  return stop
}
