import { useEffect, useEffectEvent, useId, useLayoutEffect, useRef, useState } from 'react'
import { api } from '../api'
import { isSettingsShortcut, settingsRequest, type SettingsRequest } from '../desktopSettings'
import { arrowChoices, motionChoices, setInputSettings, useInputSettings, wheelChoices } from '../inputSettings'
import { coverMax, coverMin, sorts, useDefaultSort, type Sort } from '../libraryAppearance'
import { onCommand } from '../platform'
import { PagePalettePreview } from '../reader/PagePalettePreview'
import { readingRanges } from '../reader/readingDefaults'
import { useReadingPreferences } from '../reader/readingPreferencesContext'
import { pageThemes } from '../reader/readingSettings'
import { TypographyControls } from '../reader/TypographyControls'
import { ReadingPresets } from '../reader/ReadingPresets'
import { useLocalFonts } from '../reader/localFonts'
import { presentationCapabilities, resolveTypography, type PresentationKind } from '../reader/typography'
import { changePresentation, resetPresentation, usePresentation } from '../reader/usePresentation'
import type { AppAppearance } from '../useAppAppearance'
import { UpdateChoice } from './AppUpdates'
import { AppearanceSettings } from './AppearanceSettings'
import { EInkSettings } from './EInkSettings'
import { LibraryBackupControls } from './DesktopCatalog'
import { KoreaderServer } from './KoreaderServer'
import { LocalDictionaries } from './LocalDictionaries'
import { LocalReadingFonts } from './LocalReadingFonts'
import { StartChoice } from './StartChoice'
import { StorageOverview } from './StorageOverview'
import styles from './desktopSettings.module.css'

const categories = {
  appearance: 'Appearance',
  reading: 'Reading',
  library: 'Library & Startup',
  accessibility: 'Accessibility',
  storage: 'Storage & Sync',
} as const
type Category = keyof typeof categories

const entries: { category: Category; id: string; label: string; keywords?: string }[] = [
  { category: 'appearance', id: 'theme', label: 'App theme', keywords: 'dark mode light night system color colour paper slate custom palette' },
  { category: 'reading', id: 'page-colour', label: 'Page colour', keywords: 'reading theme dark mode light night sepia paper color' },
  { category: 'reading', id: 'text-size', label: 'Text size', keywords: 'font size larger smaller print typography' },
  { category: 'reading', id: 'font', label: 'Font', keywords: 'typeface typography publisher' },
  { category: 'reading', id: 'google-fonts', label: 'Search Google Fonts', keywords: 'font family download typeface online' },
  { category: 'reading', id: 'local-fonts', label: 'Local fonts', keywords: 'import typeface ttf otf' },
  { category: 'reading', id: 'dictionaries', label: 'Dictionaries', keywords: 'look up word meaning stardict offline translate' },
  { category: 'reading', id: 'presets', label: 'Reading presets', keywords: 'large print compact low light' },
  { category: 'reading', id: 'margins', label: 'Margins', keywords: 'line length width padding' },
  { category: 'reading', id: 'line-spacing', label: 'Line spacing', keywords: 'line height leading typography' },
  { category: 'reading', id: 'paragraph', label: 'Paragraph spacing', keywords: 'typography gap' },
  { category: 'reading', id: 'letter', label: 'Letter spacing', keywords: 'tracking typography' },
  { category: 'reading', id: 'word', label: 'Word spacing', keywords: 'typography gap' },
  { category: 'reading', id: 'measure', label: 'Line width', keywords: 'length measure characters' },
  { category: 'reading', id: 'padding', label: 'Side padding', keywords: 'gutter space' },
  { category: 'reading', id: 'typography-mode', label: 'Typography mode', keywords: 'publisher reader styles' },
  { category: 'reading', id: 'warmth', label: 'Warmth', keywords: 'tint color colour amber blue light' },
  { category: 'reading', id: 'layout', label: 'Reading layout', keywords: 'scroll paged page turns' },
  { category: 'reading', id: 'justify', label: 'Justify text', keywords: 'alignment' },
  { category: 'reading', id: 'hyphens', label: 'Hyphenation', keywords: 'hyphens word break' },
  { category: 'reading', id: 'wheel', label: 'Mouse wheel', keywords: 'scroll trackpad turn page reverse' },
  { category: 'reading', id: 'arrows', label: 'Arrow keys', keywords: 'keyboard turn page left right up down' },
  { category: 'library', id: 'start', label: 'When Monterrey starts', keywords: 'startup launch open last book library gutenberg resume reopen session restore' },
  { category: 'library', id: 'sort', label: 'Default sort', keywords: 'order shelf books title author recent' },
  { category: 'library', id: 'cover-size', label: 'Cover size', keywords: 'grid shelf books density thumbnails' },
  { category: 'library', id: 'updates', label: 'Updates', keywords: 'new version release upgrade check github daily' },
  { category: 'accessibility', id: 'zoom', label: 'Interface zoom', keywords: 'app scale magnification larger smaller size reset' },
  { category: 'accessibility', id: 'motion', label: 'Motion', keywords: 'reduce animation slide movement' },
  { category: 'accessibility', id: 'system-access', label: 'System accessibility', keywords: 'reduced motion high contrast keyboard screen reader' },
  { category: 'storage', id: 'backup', label: 'Export backup', keywords: 'save library copy zip' },
  { category: 'storage', id: 'restore', label: 'Import backup', keywords: 'restore library zip' },
  { category: 'storage', id: 'storage', label: 'What’s kept on this computer', keywords: 'space disk size folder location path data books notes' },
  { category: 'storage', id: 'caches', label: 'Caches', keywords: 'clear delete space pages covers limit' },
  { category: 'storage', id: 'text-search', label: 'Search inside books', keywords: 'full text words index epub pdf find delete' },
  { category: 'storage', id: 'server', label: 'Server settings', keywords: 'sync account connect sign in offline' },
  { category: 'storage', id: 'koreader', label: 'KOReader sync', keywords: 'e-reader kobo kindle progress place kosync' },
]

function ReadingControls({ appDark, kind }: { appDark: boolean; kind: PresentationKind }) {
  const { settings: s, update, reset, isDefault } = useReadingPreferences()
  const presentation = usePresentation()
  const managed = useLocalFonts()
  const [all, setAll] = useState(false)
  const capability = presentationCapabilities[all ? 'defaults' : kind]
  const theme = presentation.defaults.pageTheme ?? s.pageTheme
  const warmth = presentation.defaults.warmth ?? s.warmth
  return <>
    <p>Set reading defaults here. Typography adjustments stay on this device. Use Aa to change typography or page colour for one book.</p>
    <p data-setting="reading-capability" tabIndex={-1}>{capability.note}</p>
    {kind !== 'defaults' && kind !== 'epub' && <button className={styles.button} type="button" onClick={() => setAll(!all)}>
      {all ? 'Show current format' : 'Edit EPUB defaults'}
    </button>}
    <div className={styles.fields}>
      <label>Page colour
        <select data-setting="page-colour" value={theme} onChange={(e) => {
          changePresentation(undefined, { pageTheme: null })
          update({ pageTheme: e.target.value as typeof s.pageTheme })
        }}>
          {pageThemes.map(({ id, label }) => <option key={id} value={id}>{id === 'auto' ? 'Follow app' : label}</option>)}
        </select>
      </label>
      {capability.layout && <label>Reading layout
        <select data-setting="layout" value={s.layout} onChange={(e) => update({ layout: e.target.value as typeof s.layout })}>
          <option value="paged">Page turns</option>
          <option value="scroll">Scroll</option>
        </select>
      </label>}
      <label>Warmth
        <input type="range" data-setting="warmth" min={readingRanges.warmth[0]} max={readingRanges.warmth[1]}
          step={0.05} value={warmth} onInput={(e) => changePresentation(undefined, { warmth: Number(e.currentTarget.value) })}
          aria-valuetext={warmth === 0 ? 'Off' : `${Math.round(warmth * 100)}%`} />
      </label>
    </div>
    <PagePalettePreview theme={theme} appDark={appDark} warmth={warmth} surroundOnly={!capability.layout} />
    {capability.text !== 'none' && <TypographyControls type={resolveTypography(s, presentation.defaults)} saved={presentation.defaults}
      transcript={capability.text === 'transcript'} managed={managed} change={(patch) => changePresentation(undefined, patch)} />}
    {capability.text === 'epub' && <LocalReadingFonts fonts={managed} choose={(font) => changePresentation(undefined, { font, mode: 'reader' })} />}
    <TurningPages />
    {capability.text !== 'none' && <LocalDictionaries />}
    <ReadingPresets settings={s} managed={managed} allowEdit={capability.text === 'epub'} />
    <button className={styles.button} type="button" disabled={isDefault && !Object.keys(presentation.defaults).length}
      onClick={() => { reset(); resetPresentation() }}>Reset reading preferences</button>
  </>
}

/** What turns a page where a book is read in pages (B17.2). */
function TurningPages() {
  const { wheel, arrows } = useInputSettings()
  return <div className={styles.fields}>
    <label>Mouse wheel, in pages
      <select data-setting="wheel" value={wheel} onChange={(e) => setInputSettings({ wheel: e.target.value as typeof wheel })}>
        {Object.entries(wheelChoices).map(([id, label]) => <option key={id} value={id}>{label}</option>)}
      </select>
    </label>
    <label>Arrow keys, in pages
      <select data-setting="arrows" value={arrows} onChange={(e) => setInputSettings({ arrows: e.target.value as typeof arrows })}>
        {Object.entries(arrowChoices).map(([id, label]) => <option key={id} value={id}>{label}</option>)}
      </select>
    </label>
  </div>
}

function Motion() {
  const { motion } = useInputSettings()
  return <label className={styles.field}>Motion
    <select data-setting="motion" value={motion} onChange={(e) => setInputSettings({ motion: e.target.value as typeof motion })}>
      {Object.entries(motionChoices).map(([id, label]) => <option key={id} value={id}>{label}</option>)}
    </select>
  </label>
}

function DefaultSort() {
  const [sort, setSort] = useDefaultSort()
  return <label className={styles.field}>Default sort
    <select data-setting="sort" value={sort} onChange={(e) => setSort(e.target.value as Sort)}>
      {Object.entries(sorts).map(([id, label]) => <option key={id} value={id}>{label}</option>)}
    </select>
  </label>
}

function InterfaceZoom() {
  const [zoom, setZoom] = useState<number>()
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  const endpoint = '/api/local/interface-zoom'

  useEffect(() => {
    let request: AbortController | undefined
    const load = () => {
      request?.abort()
      const current = request = new AbortController()
      void api<{ zoom: number }>('GET', endpoint, undefined, { signal: current.signal }).then(({ zoom }) => {
        if (!current.signal.aborted) {
          setZoom(zoom)
          setError('')
        }
      }).catch(() => {
        if (!current.signal.aborted) setError('Could not read the interface zoom.')
      })
    }
    load()
    window.addEventListener('monterrey:interface-zoom', load)
    return () => {
      request?.abort()
      window.removeEventListener('monterrey:interface-zoom', load)
    }
  }, [])

  function unavailable(step: -1 | 0 | 1) {
    return busy || zoom === undefined || (step === -1 ? zoom <= 0.5 : step === 1 ? zoom >= 2.5 : zoom === 1)
  }

  async function change(step: -1 | 0 | 1) {
    if (unavailable(step)) return
    setError('')
    setBusy(true)
    try {
      const result = await api<{ zoom: number }>('POST', endpoint, step)
      setZoom(result.zoom)
    } catch {
      setError('Could not change the interface zoom.')
    } finally {
      setBusy(false)
    }
  }

  return <fieldset className={styles.zoom} data-setting="zoom" tabIndex={-1}>
    <legend>Interface zoom</legend>
    <p>Scale the whole app without changing your saved book text size or page zoom.</p>
    <div className={styles.zoomActions}>
      <button type="button" className={styles.button} aria-disabled={unavailable(-1)} onClick={() => void change(-1)}>Zoom out</button>
      <output aria-label="Current interface zoom">{zoom === undefined ? '—' : `${Math.round(100 * zoom)}%`}</output>
      <button type="button" className={styles.button} aria-disabled={unavailable(1)} onClick={() => void change(1)}>Zoom in</button>
      <button type="button" className={styles.button} aria-disabled={unavailable(0)} onClick={() => void change(0)}>Actual size</button>
    </div>
    {error && <p role="alert">{error}</p>}
  </fieldset>
}

export function DesktopSettings({ appearance, coverWidth, setCoverWidth, openServer, readingKind }: {
  appearance: AppAppearance
  coverWidth: number
  setCoverWidth: (width: number) => void
  openServer: () => void
  readingKind: PresentationKind
}) {
  const dialog = useRef<HTMLDialogElement>(null)
  const search = useRef<HTMLInputElement>(null)
  const restoreFocus = useRef<{ trigger: HTMLElement | null; fallback?: HTMLElement | null } | null>(null)
  const id = useId()
  const panelId = `${id}-panel`
  const [open, setOpen] = useState(false)
  const [category, setCategory] = useState<Category>('appearance')
  const [query, setQuery] = useState('')
  const target = useRef<string>(undefined)
  const words = query.toLowerCase().match(/[\p{L}\p{N}]+/gu) ?? []
  const results = words.length > 0 ? entries.filter((entry) => {
    const haystack = `${entry.label} ${entry.keywords ?? ''} ${categories[entry.category]}`.toLowerCase()
    return words.every((word) => haystack.includes(word))
  }) : null

  const request = useEffectEvent(({ reading, trigger, fallback }: SettingsRequest = {}) => {
    const element = dialog.current
    if (!element?.open) {
      restoreFocus.current = {
        trigger: trigger ?? (document.activeElement instanceof HTMLElement ? document.activeElement : null),
        fallback,
      }
      setOpen(true)
    } else {
      search.current?.focus()
    }
    if (reading) {
      setCategory('reading')
      setQuery('')
    }
  })

  function close() {
    dialog.current?.close()
    const returnTo = restoreFocus.current
    const trigger = returnTo?.trigger?.isConnected ? returnTo.trigger : returnTo?.fallback
    trigger?.focus({ preventScroll: true })
    restoreFocus.current = null
    setOpen(false)
    setQuery('')
  }

  useEffect(() => {
    const stop = onCommand('settings', () => request())
    const settings = (event: Event) => request((event as CustomEvent<SettingsRequest>).detail)
    const find = (event: Event) => {
      if ((event as CustomEvent<string>).detail !== 'find' || !dialog.current?.open) return
      event.stopImmediatePropagation()
      search.current?.focus()
    }
    const key = (event: KeyboardEvent) => {
      if (!isSettingsShortcut(event)) return
      event.preventDefault()
      event.stopPropagation()
      request()
    }
    window.addEventListener(settingsRequest, settings)
    window.addEventListener('monterrey:command', find, true)
    window.addEventListener('keydown', key, true)
    return () => {
      stop()
      window.removeEventListener(settingsRequest, settings)
      window.removeEventListener('monterrey:command', find, true)
      window.removeEventListener('keydown', key, true)
    }
  }, [])

  useLayoutEffect(() => {
    const element = dialog.current
    if (!open || !element || element.open) return
    element.showModal()
    search.current?.focus({ preventScroll: true })
  }, [open])

  useLayoutEffect(() => {
    const id = target.current
    target.current = undefined
    if (id) {
      const element = dialog.current?.querySelector<HTMLElement>(`[data-setting="${id}"]`)
        ?? dialog.current?.querySelector<HTMLElement>('[data-setting="reading-capability"]')
      const details = element?.closest('details')
      if (details) details.open = true
      element?.focus()
    }
  }, [category, query])

  function choose(next: Category, focus?: string) {
    target.current = focus
    setCategory(next)
    setQuery('')
  }

  return <dialog ref={dialog} className={styles.dialog} aria-labelledby={`${id}-title`} data-desktop-settings=""
    onKeyDownCapture={(event) => {
      if (event.key !== 'Escape' || event.nativeEvent.isComposing) return
      event.preventDefault()
      event.stopPropagation()
      close()
    }} onCancel={(event) => { event.preventDefault(); close() }}>
    {open && <>
      <header className={styles.header}>
        <h2 id={`${id}-title`} className="t-section-title">Settings</h2>
        <button type="button" className={styles.button} aria-label="Close Settings" onClick={close}>×</button>
      </header>
      <div className={styles.body}>
        <div className={styles.sidebar}>
          <label className="visually-hidden" htmlFor={`${id}-search`}>Search settings</label>
          <input ref={search} id={`${id}-search`} type="search" placeholder="Search settings" value={query}
            onChange={(e) => setQuery(e.target.value)} onKeyDown={(event) => {
              if (event.key === 'Enter' && !event.nativeEvent.isComposing && results?.length === 1) {
                choose(results[0].category, results[0].id)
              }
            }} />
          <nav aria-label="Settings categories">
            {(Object.keys(categories) as Category[]).map((item) => <button type="button" key={item}
              className={styles.category} aria-controls={panelId} aria-pressed={!results && item === category}
              onClick={() => choose(item)}>{categories[item]}</button>)}
          </nav>
        </div>
        <section className={styles.panel} id={panelId} aria-labelledby={`${id}-section`}>
          <h3 className="t-section-title" id={`${id}-section`}>{results ? 'Search results' : categories[category]}</h3>
          {results ? <>
            <p role="status">{results.length ? `${results.length} ${results.length === 1 ? 'match' : 'matches'}` : 'No matching settings.'}</p>
            {results.length > 0 && <ul className={styles.results}>
              {results.map(({ id, label, category }) => <li key={id}>
                <button className={styles.category} type="button" onClick={() => choose(category, id)}>
                  <span>{label}</span><small>{categories[category]}</small>
                </button>
              </li>)}
            </ul>}
          </> : <>
            {category === 'appearance' && <>
              <AppearanceSettings appearance={appearance} />
              <EInkSettings field={styles.field} />
            </>}
            {category === 'reading' && <ReadingControls key={readingKind} appDark={appearance.dark} kind={readingKind} />}
            {category === 'library' && <>
              <StartChoice />
              <DefaultSort />
              <label className={styles.field}>Cover size
                <input type="range" data-setting="cover-size" min={coverMin} max={coverMax} step={5}
                  value={coverWidth} aria-valuetext={`${coverWidth} pixels`}
                  onChange={(e) => setCoverWidth(Number(e.target.value))} />
              </label>
              <UpdateChoice />
            </>}
            {category === 'accessibility' && <>
              <InterfaceZoom />
              <Motion />
              <details className={styles.details}>
                <summary data-setting="system-access">System accessibility</summary>
                <p>Monterrey follows your system’s contrast setting, and its reduced motion unless you always reduce it here, when the desktop webview reports them.
                  The Reading panel has a separate text size control for reflowable books.</p>
              </details>
            </>}
            {category === 'storage' && <>
              <LibraryBackupControls />
              <StorageOverview />
              <button type="button" className={styles.button} data-setting="server" onClick={() => {
                close()
                openServer()
              }}>Open Server settings</button>
              <KoreaderServer />
            </>}
          </>}
        </section>
      </div>
    </>}
  </dialog>
}
