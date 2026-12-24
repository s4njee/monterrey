import { useEffect, useState } from 'react'
import { desktop } from '../platform'
import { cropStyle, type Crop } from './comicEdges'

// The desktop always downsizes AVIF outside the main webview. Ordinary
// browsers use their native codec or the same bounded fallback on error.
const maxBytes = 64 * 1024 * 1024
let queue: Promise<unknown> = Promise.resolve()

async function avifBytes(url: string, signal: AbortSignal) {
  const response = await fetch(url, { signal })
  if (!response.ok || response.headers.get('content-type')?.split(';')[0] !== 'image/avif' || !response.body) {
    throw new Error('Could not load the AVIF page')
  }
  const reader = response.body.getReader()
  const chunks: Uint8Array[] = []
  let size = 0
  try {
    for (;;) {
      const { done, value } = await reader.read()
      if (done) break
      size += value.length
      if (size > maxBytes) throw new Error('AVIF page exceeds the size limit')
      chunks.push(value)
    }
  } finally {
    void reader.cancel().catch(() => {})
    reader.releaseLock()
  }
  const bytes = new ArrayBuffer(size)
  const output = new Uint8Array(bytes)
  let offset = 0
  for (const chunk of chunks) {
    output.set(chunk, offset)
    offset += chunk.length
  }
  return bytes
}

async function asBlob(image: ImageData) {
  const canvas = document.createElement('canvas')
  canvas.width = image.width
  canvas.height = image.height
  const context = canvas.getContext('2d')
  if (!context) throw new Error('Could not draw decoded AVIF page')
  context.putImageData(image, 0, 0)
  return new Promise<Blob>((resolve, reject) => canvas.toBlob(blob => {
    canvas.width = canvas.height = 0
    if (blob) resolve(blob)
    else reject(new Error('Could not display decoded AVIF page'))
  }))
}

function processAvif(url: string, signal: AbortSignal) {
  const job = queue.catch(() => {}).then(async () => {
    signal.throwIfAborted()
    const bytes = await avifBytes(url, signal)
    signal.throwIfAborted()
    const width = Number(new URL(url, location.href).searchParams.get('w')) || 1600
    return new Promise<ImageData>((resolve, reject) => {
      const worker = new Worker(new URL('./avif.worker.ts', import.meta.url), { type: 'module' })
      const finish = (image?: ImageData) => {
        worker.terminate()
        signal.removeEventListener('abort', stop)
        if (image) resolve(image)
        else reject(new Error('Could not decode the AVIF page'))
      }
      const stop = () => finish()
      worker.onerror = stop
      worker.onmessageerror = stop
      worker.onmessage = ({ data }: MessageEvent<ImageData | null>) => finish(data ?? undefined)
      signal.addEventListener('abort', stop, { once: true })
      worker.postMessage({ bytes, width }, [bytes])
    })
  }).then(asBlob)
  queue = job
  return job
}

export function ComicPageImage({ url, href, alt, lazy, onError, onLoad, crop }: {
  url: string; href?: string; alt: string; lazy: boolean; onError: () => void; onLoad?: () => void; crop?: Crop
}) {
  // The keyed instance releases the decoder and its blob when requesting a
  // different page or variant, including a retry of the same page.
  return <ImageAttempt key={url} url={url} avif={/\.avif$/i.test(href ?? '')} alt={alt} lazy={lazy} onError={onError} onLoad={onLoad} crop={crop} />
}

function ImageAttempt({ url, avif, alt, lazy, onError, onLoad, crop }: {
  url: string; avif: boolean; alt: string; lazy: boolean; onError: () => void; onLoad?: () => void; crop?: Crop
}) {
  const [fallback, setFallback] = useState(desktop && avif)
  const [blob, setBlob] = useState<string>()
  const [failed, setFailed] = useState(false)
  useEffect(() => { if (failed) onError() }, [failed, onError])
  useEffect(() => {
    if (!fallback || lazy) return
    const controller = new AbortController()
    let objectUrl: string | undefined
    const fail = () => { if (!controller.signal.aborted) setFailed(true) }
    void processAvif(url, controller.signal).then(result => {
      if (controller.signal.aborted) return
      objectUrl = URL.createObjectURL(result)
      setBlob(objectUrl)
    }).catch(fail)
    return () => {
      controller.abort()
      if (objectUrl) URL.revokeObjectURL(objectUrl)
    }
  }, [fallback, lazy, url])
  if (fallback && (lazy || !blob)) return null
  return <img data-comic-original="" src={fallback ? blob : url} alt={alt} draggable={false} style={cropStyle(crop)} loading={lazy ? 'lazy' : 'eager'} decoding="async" onLoad={onLoad}
    onError={() => { if (avif && !fallback) setFallback(true); else onError() }} />
}
