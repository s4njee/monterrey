import { useEffect, useRef, useState } from 'react'
import { desktop, downloadFile, saveQuotePicture } from '../platform'
import { drawQuote } from '../quotePicture'
import { quoteWithSource } from '../reader/lookBack'
import { notesFileName } from '../reader/notes'
import { ReaderDialog } from '../reader/ReaderDialog'
import styles from './shareQuote.module.css'
import pages from '../pages/pages.module.css'

const pngOf = (canvas: HTMLCanvasElement) => new Promise<Blob>((resolve, reject) =>
  canvas.toBlob((blob) => blob ? resolve(blob) : reject(new Error('The picture could not be made.')), 'image/png'))

/** A quote to share, as text or as a picture (B7.7). */
export function ShareQuote({ quote, book, close }: { quote: string; book: { title: string; authors: string[] }; close: () => void }) {
  const canvas = useRef<HTMLCanvasElement>(null)
  const [dark, setDark] = useState(false)
  const [message, setMessage] = useState('')
  const text = quoteWithSource(quote, book)
  const name = notesFileName(book, new Set()).replace(/\.md$/, '.png')
  useEffect(() => {
    void drawQuote(canvas.current!, quote, book.title, book.authors.join(', '), dark).catch((e: Error) => setMessage(e.message))
  }, [quote, book, dark])
  const act = (work: () => Promise<string | void>) => {
    setMessage('')
    work().then((done) => setMessage(done ?? '')).catch((e: Error) => { if (e.name !== 'AbortError') setMessage(e.message) })
  }
  const file = async () => new File([await pngOf(canvas.current!)], name, { type: 'image/png' })
  // Not on a server without HTTPS, and not in every browser.
  const shares = !desktop && !!navigator.canShare?.({ files: [new File([''], 'x.png', { type: 'image/png' })] })
  return <ReaderDialog title="Share quote" close={close}>
    <canvas ref={canvas} className={styles.picture} role="img" aria-label={text} />
    <div className={styles.choices} role="group" aria-label="Picture">
      <button type="button" className={pages.secondaryButton} aria-pressed={!dark} onClick={() => setDark(false)}>Light</button>
      <button type="button" className={pages.secondaryButton} aria-pressed={dark} onClick={() => setDark(true)}>Dark</button>
    </div>
    <div className={styles.choices}>
      {shares && <>
        <button type="button" className={pages.secondaryButton} onClick={() => act(async () => { await navigator.share({ files: [await file()] }) })}>Share picture</button>
        <button type="button" className={pages.secondaryButton} onClick={() => act(async () => { await navigator.share({ text }) })}>Share text</button>
      </>}
      <button type="button" className={pages.secondaryButton} onClick={() => act(async () => {
        if (desktop) return (await saveQuotePicture(await file())).saved ? 'Picture saved.' : undefined
        downloadFile(name, await file())
      })}>Save picture</button>
      <button type="button" className={pages.secondaryButton} onClick={() => act(async () => {
        if (!navigator.clipboard) throw new Error('This browser can’t copy without HTTPS. Select the text below to copy it.')
        await navigator.clipboard.writeText(text)
        return 'Copied.'
      })}>Copy text</button>
    </div>
    <p role="status">{message}</p>
    <p className={styles.text}>{text}</p>
  </ReaderDialog>
}
