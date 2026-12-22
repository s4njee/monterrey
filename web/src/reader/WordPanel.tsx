// What the installed dictionaries say about a word, in a small panel over the
// page (backlog B4.6), and whether looked-up words are kept (B4.7).
import { useEffect, useState } from 'react'
import { keepWord, setKeepsWords, useKeepsWords } from '../words'
import { lookUp, meaningOf, type LookupResult } from './dictionaries'
import { ReaderDialog } from './ReaderDialog'
import styles from './reader.module.css'

export type WordHit = { term: string; language?: string; sentence?: string }

export function WordPanel({ hit, bookId, elsewhere, openElsewhere, translate, close }: {
  hit: WordHit; bookId?: string; elsewhere: string
  openElsewhere: () => void; translate: () => void; close: () => void
}) {
  const [results, setResults] = useState<LookupResult[]>()
  const [error, setError] = useState('')
  const [keepError, setKeepError] = useState('')
  const keeps = useKeepsWords()
  const { term, sentence, language } = hit
  useEffect(() => {
    const controller = new AbortController()
    lookUp(term, controller.signal).then(setResults).catch((cause: Error) => {
      if (!controller.signal.aborted) setError(cause.message)
    })
    return () => controller.abort()
  }, [term])
  const ready = Boolean(results || error)
  const meaning = results ? meaningOf(results) : ''
  useEffect(() => {
    if (!ready || !keeps || !bookId) return
    let live = true
    keepWord(bookId, { term, sentence, language, meaning }).then(() => { if (live) setKeepError('') })
      .catch((cause: Error) => { if (live) setKeepError(`This word wasn't kept. ${cause.message}`) })
    return () => { live = false }
  }, [ready, keeps, bookId, term, sentence, language, meaning])
  return <ReaderDialog title={term} close={close}>
    <div className={styles.wordResults} aria-live="polite" tabIndex={0} role="region" aria-label="Meanings">
      {!ready && <p role="status">Looking up…</p>}
      {error && <p role="alert">{error}</p>}
      {results?.length === 0 && <p>No installed dictionary has “{term}”.</p>}
      {results?.map((result) => <section key={result.dictionary} lang={language}>
        <h3 className="t-label">{result.dictionary}</h3>
        {result.entries.map((entry, i) => <div key={i}>
          {entry.word !== term && <p className={styles.headword}>{entry.word}</p>}
          <p className={styles.meaning}>{entry.text}</p>
        </div>)}
      </section>)}
    </div>
    <div className={styles.noticeActions}>
      <button className={styles.control} type="button" onClick={openElsewhere}>{elsewhere}</button>
      <button className={styles.control} type="button" onClick={translate}>Translate</button>
    </div>
    {bookId && <label className={styles.keepWords}>
      <input type="checkbox" checked={keeps} onChange={(event) => setKeepsWords(event.target.checked)} />
      Keep words I look up, with their sentence
    </label>}
    {keepError && <p role="alert">{keepError}</p>}
  </ReaderDialog>
}
