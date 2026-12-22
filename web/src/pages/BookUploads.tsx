import { useEffect, useRef, useState, type DragEvent } from 'react'
import { detailHref } from '../api'
import { BOOK_FILES, formatBytes, formatDuration } from './uploadFormat'
import { cancelUploads, forgetUpload, onUploaded, resumeUploads, uploadBooks, useUploadQueue, type UploadProgress } from './uploadQueue'
import styles from './pages.module.css'

export function BookUploads({ onComplete }: { onComplete: () => void }) {
  const input = useRef<HTMLInputElement>(null)
  const [dragging, setDragging] = useState(false)
  const { progress, results, stopped } = useUploadQueue()

  useEffect(() => { onUploaded(onComplete) }, [onComplete])
  useEffect(() => { resumeUploads().catch(() => {}) }, [])

  function dragOver(event: DragEvent) {
    if (!event.dataTransfer.types.includes('Files')) return
    event.preventDefault()
    event.dataTransfer.dropEffect = 'copy'
    setDragging(true)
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
        void uploadBooks(Array.from(event.dataTransfer.files))
      }}>
      <p>Drop EPUB, PDF, comic or text files here. Kindle and FB2 books need Calibre on the server.</p>
      <input type="file" aria-label="Book files" accept={BOOK_FILES} multiple hidden ref={input} onChange={(event) => {
        const files = Array.from(event.currentTarget.files ?? [])
        event.currentTarget.value = ''
        void uploadBooks(files)
      }} />
      <button type="button" className={styles.secondaryButton}
        onClick={() => input.current?.click()}>Choose files</button>
    </div>
    {progress && <UploadBar progress={progress} onCancel={cancelUploads} />}
    {!progress && stopped.length > 0 && <div className={styles.uploadStopped}>
      <p>{stopped.length === 1 ? 'This upload isn’t finished.' : 'These uploads aren’t finished.'} Choose the same {stopped.length === 1 ? 'file' : 'files'} again to go on where {stopped.length === 1 ? 'it' : 'they'} stopped.</p>
      <ul className={styles.uploadResults}>
        {stopped.map((u) => <li key={u.id}>
          {u.filename} · {Math.floor((u.received / u.size) * 100)}% of {formatBytes(u.size)} sent{' '}
          <button type="button" className={styles.linkButton} aria-label={`Remove ${u.filename}`} onClick={() => { void forgetUpload(u.id) }}>Remove</button>
        </li>)}
      </ul>
    </div>}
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

function UploadBar({ progress: p, onCancel }: { progress: UploadProgress; onCancel: () => void }) {
  const percent = p.total > 0 ? Math.floor((p.sent / p.total) * 100) : 0
  const left = p.rate && p.rate > 0 ? (p.total - p.sent) / p.rate : undefined
  const of = p.count > 1 ? ` (${p.index + 1} of ${p.count})` : ''
  const label = p.phase === 'adding' ? `Adding ${p.name} to the library${of}…`
    : p.phase === 'waiting' ? `Lost the connection while sending ${p.name}${of}. It goes on by itself when the server answers.`
      : `Uploading ${p.name}${of}`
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
