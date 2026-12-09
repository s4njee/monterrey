import { useEffect, useId, useMemo, useState } from 'react'
import { api } from '../api'
import { searchGoogleFonts, type CatalogFont } from './googleFonts'
import { installGoogleFont, type LocalFont } from './localFonts'
import styles from './typography.module.css'

const PAGE = 12

export function GoogleFontPicker({ installed, font, choose }: {
  installed: readonly LocalFont[]; font: string; choose: (id: string) => void
}) {
  const [open, setOpen] = useState(false)
  const [query, setQuery] = useState('')
  const [limit, setLimit] = useState(PAGE)
  const [catalog, setCatalog] = useState<CatalogFont[]>()
  const [loadError, setLoadError] = useState(false)
  const [attempt, setAttempt] = useState(0)
  const [busy, setBusy] = useState<string>()
  const [error, setError] = useState('')
  const [status, setStatus] = useState('')
  const results = useMemo(() => searchGoogleFonts(catalog ?? [], query), [catalog, query])
  const hint = useId()

  useEffect(() => {
    if (!open || catalog) return
    const controller = new AbortController()
    void api<{ fonts: CatalogFont[] }>('GET', '/api/local/google-fonts', undefined, { signal: controller.signal })
      .then(({ fonts }) => { if (!controller.signal.aborted) setCatalog(fonts) })
      .catch(() => { if (!controller.signal.aborted) setLoadError(true) })
    return () => controller.abort()
  }, [open, catalog, attempt])

  async function select(item: CatalogFont, saved: boolean) {
    setError('')
    setStatus('')
    setBusy(item.id)
    try {
      if (!saved) await installGoogleFont(item.id)
      choose(item.id)
      setStatus(`${item.name} selected. It’s available offline on this device.`)
    } catch (cause) {
      setError((cause as Error).message)
    } finally {
      setBusy(undefined)
    }
  }

  return <details className={styles.googleFonts} onToggle={(event) => setOpen(event.currentTarget.open)}>
    <summary data-setting="google-fonts">Search Google Fonts</summary>
    <p id={hint}>Search by family name. Only downloading a new font needs internet.</p>
    <label>Google Fonts family
      <input type="search" value={query} placeholder="e.g. Lora or Open Sans" aria-describedby={hint}
        maxLength={100} onChange={(event) => { setQuery(event.currentTarget.value); setLimit(PAGE) }} />
    </label>
    {!catalog && !loadError && <p role="status">Opening the font catalog…</p>}
    {loadError && <p role="alert">Could not open the font catalog.{' '}
      <button type="button" onClick={() => { setLoadError(false); setAttempt((n) => n + 1) }}>Retry</button>
    </p>}
    {catalog && query.trim() && <>
      <p className={styles.googleCount} role="status">{results.length
        ? `${results.length} ${results.length === 1 ? 'family' : 'families'} found` : 'No matching font families.'}</p>
      {!!results.length && <ul className={styles.googleResults} aria-label="Google Fonts results">
        {results.slice(0, limit).map((item) => {
          const saved = installed.some(({ id }) => id === item.id)
          const selected = font === item.id && saved
          const action = busy === item.id ? 'Downloading…' : selected ? 'Selected' : saved ? 'Use' : 'Download & use'
          return <li key={item.id}>
            <span>{item.name}</span>
            <button type="button" disabled={!!busy || selected} aria-label={`${action} ${item.name}`}
              onClick={() => void select(item, saved)}>{action}</button>
          </li>
        })}
      </ul>}
      {results.length > limit && <button type="button" onClick={() => setLimit((n) => n + PAGE)}>More results</button>}
    </>}
    {status && <p role="status">{status}</p>}
    {error && <p role="alert">{error}</p>}
  </details>
}
