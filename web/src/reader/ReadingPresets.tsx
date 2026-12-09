import { useState } from 'react'
import { fonts, pageThemes, type ReadingSettings } from './readingSettings'
import { TypographyControls, type TypographyControlProps } from './TypographyControls'
import { applyTypeChange, resolveTypography, type ReadingPreset, type TypeField, type TypePatch } from './typography'
import { changePresentation, removeReadingPreset, saveReadingPreset, usePresentation } from './usePresentation'
import styles from './typography.module.css'

const labels: Record<TypeField, string> = {
  size: 'Text size', mode: 'Typography mode', font: 'Font', margins: 'Margins',
  lineHeight: 'Line spacing', paragraph: 'Paragraph spacing', letter: 'Letter spacing', word: 'Word spacing',
  measure: 'Line width', padding: 'Side padding', justify: 'Alignment', hyphens: 'Hyphenation',
  pageTheme: 'Page colour', warmth: 'Warmth',
}
function description(key: TypeField, value: TypePatch[TypeField], managed: TypographyControlProps['managed']) {
  if (key === 'font') return fonts.find((font) => font.id === value)?.label
    ?? managed?.find((font) => font.id === value)?.name ?? 'Local font (fallback if missing)'
  if (key === 'pageTheme') return value === 'auto' ? 'Follow app' : pageThemes.find((theme) => theme.id === value)?.label
  if (key === 'warmth') return `${Math.round(Number(value) * 100)}%`
  if (key === 'justify') return value ? 'Justified' : 'Start'
  if (key === 'hyphens') return value ? 'Use book language' : 'Off'
  if (key === 'size' || key === 'padding') return `${value} px`
  if (key === 'measure') return `${value} characters`
  if (key === 'letter' || key === 'word' || key === 'paragraph') return `${value} em`
  return String(value)
}

const transcriptFields = ['size', 'lineHeight', 'measure', 'margins', 'padding', 'warmth', 'pageTheme']
const artworkFields = ['warmth', 'pageTheme']

export function ReadingPresets({ settings, managed, applyBook, surface = 'epub', allowEdit = surface === 'epub' }: {
  settings: ReadingSettings
  managed?: TypographyControlProps['managed']
  applyBook?: (values: TypePatch) => void
  surface?: 'epub' | 'transcript' | 'artwork'
  allowEdit?: boolean
}) {
  const state = usePresentation()
  const [id, setId] = useState('')
  const selected = state.presets.find((p) => p.id === id) ?? state.presets[0]
  const [draft, setDraft] = useState<ReadingPreset>()
  const [status, setStatus] = useState('')
  const [remove, setRemove] = useState(false)
  const fields = Object.entries(selected?.values ?? {}) as [TypeField, TypePatch[TypeField]][]
  const allowed = (key: TypeField) => surface === 'epub' || (surface === 'transcript' ? transcriptFields : artworkFields).includes(key)
  const bookValues = Object.fromEntries(fields.filter(([key]) => allowed(key))) as TypePatch

  return <details className={styles.controls}>
    <summary data-setting="presets">Reading presets</summary>
    <p>Preview a preset’s fields, then copy them to this book or your reading defaults. Editing the preset won’t change books that already used it.</p>
    {selected && <>
      <label>Preset
        <select value={selected.id} onChange={(event) => {
          setId(event.currentTarget.value)
          setDraft(undefined)
          setStatus('')
          setRemove(false)
        }}>
          {state.presets.map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}
        </select>
      </label>
      <dl aria-label="Preset changes">{fields.map(([key, value]) => <div key={key} className={styles.row}>
        <dt>{labels[key]}</dt><dd>{description(key, value, managed)}{applyBook && !allowed(key) ? ' · skipped for this format' : ''}</dd>
      </div>)}</dl>
      <div className={styles.row}>
        {applyBook && <button type="button" disabled={!Object.keys(bookValues).length} onClick={() => {
          applyBook(bookValues)
          setStatus(`${selected.name} applied to this book.`)
        }}>Apply to this book</button>}
        <button type="button" disabled={!fields.length} onClick={() => {
          changePresentation(undefined, selected.values)
          setStatus(`${selected.name} applied to reading defaults.`)
        }}>Apply as reading default</button>
        {allowEdit && <>
          <button type="button" onClick={() => { setDraft(selected); setRemove(false) }}>Edit preset</button>
          <button type="button" onClick={() => { setRemove(true); setDraft(undefined) }}>Delete preset…</button>
        </>}
      </div>
      {remove && <p>Delete {selected.name} from the preset list?
        <button type="button" onClick={() => {
          removeReadingPreset(selected.id)
          setRemove(false)
          setStatus('Preset deleted. Applied settings were kept.')
        }}>Delete</button>
        <button type="button" onClick={() => setRemove(false)}>Cancel</button>
      </p>}
    </>}
    {allowEdit && <button type="button" disabled={state.presets.length >= 48} onClick={() => {
      setRemove(false)
      setDraft({ id: `preset-${Date.now().toString(36)}`, name: '', values: { ...state.defaults } })
    }}>New preset…</button>}
    {draft && <div className={styles.controls}>
      <label>Preset name <input type="text" maxLength={60} value={draft.name}
        onChange={(event) => setDraft({ ...draft, name: event.currentTarget.value })} /></label>
      <TypographyControls type={resolveTypography(settings, state.defaults, draft.values)}
        saved={draft.values} managed={managed}
        change={(patch) => setDraft({ ...draft, values: applyTypeChange(draft.values, patch) })} />
      <label>Page colour in preset
        <select value={draft.values.pageTheme ?? ''} onChange={(event) =>
          setDraft({ ...draft, values: applyTypeChange(draft.values, { pageTheme: (event.currentTarget.value || null) as TypePatch['pageTheme'] | null }) })}>
          <option value="">Leave unchanged</option>
          {pageThemes.map((theme) => <option key={theme.id} value={theme.id}>{theme.id === 'auto' ? 'Follow app' : theme.label}</option>)}
        </select>
      </label>
      <label>Warmth in preset
        <input type="number" inputMode="numeric" placeholder="Unchanged" min={0} max={100} step={1}
          value={draft.values.warmth === undefined ? '' : Math.round(draft.values.warmth * 100)}
          onChange={(event) => {
            const value = event.currentTarget.value
            setDraft({ ...draft, values: applyTypeChange(draft.values, { warmth: value === '' ? null : Number(value) / 100 }) })
          }} /> %
      </label>
      <div className={styles.row}>
        <button type="button" disabled={!draft.name.trim() || !Object.keys(draft.values).length} onClick={() => {
          saveReadingPreset({ ...draft, name: draft.name.trim() })
          setId(draft.id)
          setDraft(undefined)
          setStatus('Preset saved without changing any book.')
        }}>Save preset</button>
        <button type="button" onClick={() => setDraft(undefined)}>Discard preset edits</button>
      </div>
    </div>}
    {status && <p role="status">{status}</p>}
  </details>
}
