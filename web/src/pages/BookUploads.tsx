import { useRef, useState, type DragEvent } from 'react'
import { detailHref, uploadFile } from '../api'
import { formatBytes, formatDuration } from './uploadFormat'
import styles from './pages.module.css'

type Result = { name: string; id: string } | { name: string; error: string }

/** The upload in progress: which file, and bytes sent across all the chosen files. */
type Progress = {
  name: string
  index: number
  count: number
  sent: number
  total: number
  /** Bytes per second over the last few seconds, once known. */
  rate?: number
  /** This file is sent; the server is adding it to the library. */
  adding: boolean
}

export function BookUploads({ onComplete }: { onComplete: () => void }) {
  const input = useRef<HTMLInputElement>(null)
  const busy = useRef(false)
  const cancel = useRef<AbortController | null>(null)
  const [dragging, setDragging] = useState(false)
  const [progress, setProgress] = useState<Progress | null>(null)
  const [results, setResults] = useState<Result[]>([])

  async function upload(files: File[]) {
    if (!files.length || busy.current) return
    busy.current = true
    const controller = new AbortController()
    cancel.current = controller
    setResults([])
    const total = files.reduce((sum, file) => sum + file.size, 0)
    // Recent [time, bytes sent] samples, for the speed and time left.
    const samples: [number, number][] = [[performance.now(), 0]]
    let done = 0
    let added = false
    for (const [index, file] of files.entries()) {
      if (controller.signal.aborted) {
        setResults((items) => [...items, { name: file.name, error: 'Not uploaded.' }])
        continue
      }
      const base = { name: file.name, index, count: files.length, total }
      setProgress({ ...base, sent: done, adding: false })
      try {
        const { id } = await uploadFile<{ id: string }>(
          `/api/admin/uploads?${new URLSearchParams({ filename: file.name })}`,
          file,
          ({ loaded }) => {
            const sent = done + Math.min(loaded, file.size)
            const now = performance.now()
            samples.push([now, sent])
            while (samples.length > 2 && now - samples[0][0] > 5000) samples.shift()
            const [t0, b0] = samples[0]
            const rate = now - t0 > 1000 ? ((sent - b0) * 1000) / (now - t0) : undefined
            setProgress({ ...base, sent, rate, adding: loaded >= file.size })
          },
          controller.signal,
        )
        setResults((items) => [...items, { name: file.name, id }])
        added = true
      } catch (error) {
        const message = error instanceof DOMException && error.name === 'AbortError'
          ? 'Cancelled.'
          : error instanceof Error ? error.message : 'Upload failed.'
        setResults((items) => [...items, { name: file.name, error: message }])
      }
      done += file.size
    }
    busy.current = false
    cancel.current = null
    setProgress(null)
    if (added) onComplete()
  }

  function dragOver(event: DragEvent) {
    if (!event.dataTransfer.types.includes('Files')) return
    event.preventDefault()
    event.dataTransfer.dropEffect = busy.current ? 'none' : 'copy'
    setDragging(!busy.current)
  }

  return <section className={styles.uploads} aria-labelledby="upload-heading">
    <h3 className="t-card-title" id="upload-heading">Upload books</h3>
    <div className={styles.dropZone} data-dragging={dragging || undefined}
      onDragOver={dragOver}
      onDragLeave={(event) => {
        if (!(event.relatedTarget instanceof Node) || !event.currentTarget.contains(event.relatedTarget)) setDragging(false)
      }}
      onDrop={(event) => {
        event.preventDefault()
        setDragging(false)
        void upload(Array.from(event.dataTransfer.files))
      }}>
      <p>Drop EPUB, CBZ or PDF files here.</p>
      <input type="file" aria-label="Book files" accept=".epub,.cbz,.pdf" multiple hidden ref={input} onChange={(event) => {
        const files = Array.from(event.currentTarget.files ?? [])
        event.currentTarget.value = ''
        void upload(files)
      }} />
      <button type="button" className={styles.secondaryButton} disabled={Boolean(progress)}
        onClick={() => input.current?.click()}>Choose files</button>
    </div>
    {progress && <UploadBar progress={progress} onCancel={() => cancel.current?.abort()} />}
    <div role="status" aria-live="polite">
      {results.length > 0 && <ul className={styles.uploadResults}>
        {results.map((result, index) => <li key={index}>
          {'id' in result
            ? <><a className={styles.linkButton} href={detailHref(result.id)}>{result.name}</a> added to Uploads.</>
            : <>{result.name} · {result.error}</>}
        </li>)}
      </ul>}
    </div>
  </section>
}

function UploadBar({ progress: p, onCancel }: { progress: Progress; onCancel: () => void }) {
  const percent = p.total > 0 ? Math.floor((p.sent / p.total) * 100) : 0
  const left = p.rate && p.rate > 0 ? (p.total - p.sent) / p.rate : undefined
  const of = p.count > 1 ? ` (${p.index + 1} of ${p.count})` : ''
  const label = p.adding ? `Adding ${p.name} to the library${of}…` : `Uploading ${p.name}${of}`
  return <div className={styles.uploadProgress}>
    <p className={styles.uploadName}>{label}</p>
    <div className={styles.uploadTrack} role="progressbar" aria-label="Upload progress"
      aria-valuemin={0} aria-valuemax={100} aria-valuenow={percent}
      aria-valuetext={`${percent}%, ${formatBytes(p.sent)} of ${formatBytes(p.total)}`}>
      <div className={styles.uploadFill} style={{ width: `${percent}%` }} />
    </div>
    <div className={styles.uploadMeta}>
      <span>
        {percent}% · {formatBytes(p.sent)} of {formatBytes(p.total)}
        {p.rate !== undefined && <> · {formatBytes(p.rate)}/s</>}
        {left !== undefined && p.sent < p.total && <> · {formatDuration(left)} left</>}
      </span>
      <button type="button" className={styles.linkButton} onClick={onCancel}>Cancel</button>
    </div>
  </div>
}
