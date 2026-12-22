// Words you looked up (backlog B4.7): a list, flash cards, and a CSV for Anki.
// Also where looking up and translating are set up on this device (B4.6).
import { useEffect, useMemo, useState, type ReactNode } from 'react'
import { readerHref } from '../api'
import { desktop, downloadText, saveWordsCsv } from '../platform'
import { lookUp, meaningOf, useDictionaries } from '../reader/dictionaries'
import { wiktionaryUrl } from '../reader/lookup'
import { chooseService, chosenService, translateServices, type TranslateService } from '../reader/translate'
import { forgetWord, listWords, review, setKeepsWords, updateWord, useKeepsWords, wordsCsv, type KeptWord } from '../words'
import pages from './pages.module.css'
import styles from './words.module.css'

function Cards({ words, save, done }: { words: KeptWord[]; save: (word: KeptWord, change: Partial<KeptWord['value']>) => void; done: () => void }) {
  // The cards due when the review began.
  const [queue, setQueue] = useState(() => words)
  const [shown, setShown] = useState(false)
  const [looked, setLooked] = useState('')
  const word = queue[0]
  if (!word) return <section className={styles.card} aria-live="polite">
    <p className="t-card-title">All done for now</p>
    <button type="button" className={pages.primaryButton} autoFocus onClick={done}>Back to the list</button>
  </section>
  const { value: v } = word
  const meaning = v.meaning || looked
  const answer = (known: boolean) => {
    const change = { ...review(v.box, known, Date.now()), meaning }
    save(word, change)
    // One not known comes round again from its new box.
    setQueue(known ? queue.slice(1) : [...queue.slice(1), { ...word, value: { ...v, ...change } }])
    setShown(false)
    setLooked('')
  }
  const show = () => {
    setShown(true)
    if (!v.meaning) void lookUp(v.word).then((results) => setLooked(meaningOf(results))).catch(() => {})
  }
  return <section className={styles.card} aria-live="polite">
    <p className="t-caption">{queue.length === 1 ? 'Last card' : `${queue.length} cards left`}</p>
    <h2 className="t-screen-title" lang={v.language || undefined}>{v.word}</h2>
    {v.sentence && <p className={styles.sentence} lang={v.language || undefined}>{v.sentence}</p>}
    {!shown ? <button key="show" type="button" className={pages.primaryButton} autoFocus onClick={show}>Show meaning</button> : <>
      <p className={styles.meaning}>{meaning || 'No meaning was kept with this word.'}</p>
      {!meaning && !desktop && <a href={wiktionaryUrl(v.word, v.language)} target="_blank" rel="noreferrer">Look up in Wiktionary</a>}
      <p className="t-caption">{word.bookTitle}</p>
      <div className={styles.row}>
        <button type="button" className={pages.secondaryButton} onClick={() => answer(false)}>Didn’t know it</button>
        <button key="knew" type="button" className={pages.primaryButton} autoFocus onClick={() => answer(true)}>Knew it</button>
      </div>
    </>}
    <button type="button" className={pages.linkButton} onClick={done}>Stop</button>
  </section>
}

export function WordsPage({ actions }: { actions?: ReactNode }) {
  const [words, setWords] = useState<KeptWord[]>()
  const [now, setNow] = useState(() => Date.now())
  const [query, setQuery] = useState('')
  const [reviewing, setReviewing] = useState<KeptWord[]>()
  const [message, setMessage] = useState('')
  const [service, setService] = useState(chosenService)
  const keeps = useKeepsWords()
  const dictionaries = useDictionaries()

  const load = () => listWords().then((list) => { setWords(list); setNow(Date.now()) })
    .catch((e: Error) => { setMessage(e.message); setWords((old) => old ?? []) })
  useEffect(() => { void load() }, [])

  const due = useMemo(() => (words ?? []).filter((w) => w.value.due <= now).sort((a, b) => a.value.due - b.value.due), [words, now])
  const q = query.trim().toLowerCase()
  const shown = (words ?? []).filter(({ value: v, bookTitle }) =>
    !q || [v.word, v.meaning, v.sentence, bookTitle].some((text) => text.toLowerCase().includes(q)))

  function save(word: KeptWord, change: Partial<KeptWord['value']>) {
    updateWord(word, change)
      .then(() => setMessage(''), (e: Error) => setMessage(`That answer wasn't saved. ${e.message}`))
  }

  async function remove(word: KeptWord) {
    try {
      await forgetWord(word.bookId, word.id)
      setWords((list) => list?.filter((w) => w !== word))
      setMessage(`${word.value.word} removed.`)
    } catch (e) { setMessage((e as Error).message) }
  }

  async function exportCsv() {
    const csv = wordsCsv(words ?? [])
    try {
      if (desktop) {
        const { saved } = await saveWordsCsv(csv)
        if (saved) setMessage('Words saved.')
        return
      }
      downloadText('Cafe words.csv', csv, 'text/csv')
    } catch (e) { setMessage((e as Error).message) }
  }

  return <>
    <header className={pages.header}>
      <h1 className="t-screen-title">Words</h1>
      <nav className={pages.headerActions} aria-label="Account controls">{actions}</nav>
    </header>
    <div className={pages.rule} />
    {message && <p role="status" className="t-caption">{message}</p>}
    {reviewing ? <Cards words={reviewing} save={save} done={() => { setReviewing(undefined); void load() }} /> : <>
      <section className={styles.settings} aria-label="Looking up and translating">
        <label><input type="checkbox" checked={keeps} onChange={(e) => setKeepsWords(e.target.checked)} /> Keep words I look
          up on this device, with their sentence and book</label>
        <label>Translate with <select value={service ?? ''} onChange={(e) => {
          const next = (e.target.value || undefined) as TranslateService | undefined
          chooseService(next)
          setService(next)
        }}>
          <option value="">Ask me first</option>
          {translateServices.map((s) => <option key={s.id} value={s.id}>{s.name}</option>)}
        </select></label>
        {dictionaries && <p className="t-caption">{dictionaries.length
          ? `Dictionaries: ${dictionaries.map((d) => d.name).join(', ')}.`
          : desktop ? 'No dictionaries yet. Add one in Settings, under Reading.' : 'No dictionaries yet. An admin can add them on the Admin page.'}</p>}
      </section>
      {words && words.length > 0 && <div className={styles.row}>
        <button type="button" className={pages.primaryButton} disabled={!due.length} onClick={() => setReviewing(due)}>
          {due.length ? `Review ${due.length} ${due.length === 1 ? 'word' : 'words'}` : 'Nothing to review yet'}</button>
        <button type="button" className={pages.secondaryButton} onClick={() => void exportCsv()}>Export for Anki (CSV)</button>
        <input type="search" className={styles.search} aria-label="Search words" placeholder="Search words" value={query}
          onChange={(e) => setQuery(e.target.value)} />
      </div>}
      {!words ? <p role="status">Loading words…</p> : !words.length ? <p className="t-body">
        {keeps ? 'Words you look up while reading show here.' : 'Turn on keeping words, and the ones you look up while reading show here.'}
      </p> : !shown.length ? <p>No words match.</p> : <ul className={styles.list}>
        {shown.map((word) => <li key={word.bookId + word.id}>
          <div>
            <h2 className="t-card-title" lang={word.value.language || undefined}>{word.value.word}</h2>
            {word.value.sentence && <p className={styles.sentence} lang={word.value.language || undefined}>{word.value.sentence}</p>}
            {word.value.meaning && <details><summary>Meaning</summary><p className={styles.meaning}>{word.value.meaning}</p></details>}
            <a className="t-caption" href={readerHref(word.bookId)}>{word.bookTitle}</a>
          </div>
          <button type="button" className={pages.linkButton} aria-label={`Remove ${word.value.word}`} onClick={() => void remove(word)}>Remove</button>
        </li>)}
      </ul>}
    </>}
  </>
}
