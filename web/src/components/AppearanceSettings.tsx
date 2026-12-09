import { useRef, useState, type CSSProperties, type FormEvent } from 'react'
import { api } from '../api'
import {
  appThemes, bodyContrast, decodePalette, effectiveBuiltin, encodePalette, PALETTE_FILE_LIMIT, PALETTE_LIMIT,
  paletteFor, paletteVariables, type BuiltinTheme, type CustomPalette, type PaletteColors, type PaletteDraft, type ThemeChoice,
} from '../theme'
import type { AppAppearance } from '../useAppAppearance'
import shared from './desktopSettings.module.css'
import styles from './appearanceSettings.module.css'

type Edit = { original: PaletteDraft; draft: PaletteDraft; existing?: CustomPalette; imported?: boolean }
const colors = { bg: 'Window', surface: 'Panels', ink: 'Text', accent: 'Accent' } as const
const presets = Object.entries(appThemes) as [BuiltinTheme, typeof appThemes[BuiltinTheme]][]

function AppPreview({ colors, label, builtin, moreContrast }: {
  colors: PaletteColors; label: string; builtin?: BuiltinTheme; moreContrast: boolean
}) {
  const vars = builtin ? undefined : paletteVariables(colors, moreContrast)
  return <figure className={styles.preview} data-theme={builtin} style={vars as CSSProperties} aria-label={`${label} preview`}>
    <figcaption>Interface preview · {label}</figcaption>
    <div className={styles.mockPanel}>
      <strong>Your library</strong>
      <span>Pick up where you left off.</span>
      <span className={styles.mockButton}>Continue reading</span>
    </div>
  </figure>
}

export function AppearanceSettings({ appearance }: { appearance: AppAppearance }) {
  const { choice, palettes, systemDark, moreContrast, choose } = appearance
  const selected = palettes.find((p) => p.id === choice)
  const effective = effectiveBuiltin(choice, systemDark)
  const [edit, setEdit] = useState<Edit>()
  const [confirm, setConfirm] = useState<CustomPalette>()
  const [message, setMessage] = useState('')
  const [error, setError] = useState('')
  const [busy, setBusy] = useState(false)
  const input = useRef<HTMLInputElement>(null)
  const themePicker = useRef<HTMLSelectElement>(null)
  const draft = edit?.draft
  const rating = draft && bodyContrast(draft.colors)
  const changedAccent = draft && paletteVariables(draft.colors, moreContrast)['--color-accent'] !== draft.colors.accent.toUpperCase()

  function start(original: PaletteDraft, existing?: CustomPalette, imported = false) {
    setMessage('')
    setError('')
    setConfirm(undefined)
    setEdit({ original, draft: original, existing, imported })
  }

  function cancel() {
    setEdit(undefined)
    setError('')
    themePicker.current?.focus()
  }

  function apply(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    if (!edit) return
    setError('')
    try {
      appearance.save(edit.draft, edit.existing?.id)
      setMessage(`${edit.draft.name.trim()} is now the app theme.`)
      setEdit(undefined)
      themePicker.current?.focus()
    } catch (cause) {
      setError((cause as Error).message || 'Could not save this palette on this device.')
    }
  }

  async function importFile(file: File | undefined) {
    if (!file) return
    setError('')
    try {
      if (file.size > PALETTE_FILE_LIMIT) throw new Error('This palette file is too large.')
      start(decodePalette(await file.text()), undefined, true)
    } catch (cause) {
      setError((cause as Error).message || 'Could not open this palette.')
    }
  }

  async function exportFile(palette: CustomPalette) {
    setBusy(true)
    setError('')
    setMessage('')
    try {
      const { saved } = await api<{ saved: boolean }>('POST', '/api/local/palettes/export', encodePalette(palette))
      if (saved) setMessage('Palette exported.')
    } catch (cause) {
      setError((cause as Error).message)
    } finally { setBusy(false) }
  }

  function remove(palette: CustomPalette) {
    setError('')
    try {
      appearance.remove(palette.id)
      setConfirm(undefined)
      setMessage('Palette deleted. The app is back to Paper.')
      themePicker.current?.focus()
    } catch (cause) {
      setError((cause as Error).message)
    }
  }

  return <>
    <p>Choose how Monterrey looks. Book pages have their own colours in Reading.</p>
    <label className={shared.field}>App theme
      <select ref={themePicker} data-setting="theme" value={choice} onChange={(e) => {
        choose(e.target.value as ThemeChoice)
        setConfirm(undefined)
        setMessage('')
      }}>
        <option value="system">Follow system</option>
        {presets.map(([id, { label }]) => <option key={id} value={id}>{label}</option>)}
        {palettes.length > 0 && <optgroup label="Your palettes">
          {palettes.map(({ id, name }) => <option key={id} value={id}>{name}</option>)}
        </optgroup>}
      </select>
    </label>
    {!draft && <AppPreview colors={paletteFor(choice, palettes, systemDark)} builtin={selected ? undefined : effective} moreContrast={moreContrast}
      label={selected?.name ?? (choice === 'system' ? `Follow system · ${appThemes[effective].label}` : appThemes[effective].label)} />}
    <div className={styles.actions}>
      <button className={shared.button} type="button" disabled={palettes.length >= PALETTE_LIMIT} onClick={() => {
        const base = selected?.base ?? effective
        start({ name: '', base, colors: { ...appThemes[base].colors } })
      }}>New palette…</button>
      {selected && <>
        <button className={shared.button} type="button" onClick={() => start(selected, selected)}>Edit palette…</button>
        <button className={shared.button} type="button" disabled={busy} onClick={() => void exportFile(selected)}>Export palette…</button>
        <button className={shared.button} type="button" onClick={() => { setEdit(undefined); setConfirm(selected) }}>Delete palette…</button>
      </>}
      <button className={shared.button} type="button" onClick={() => input.current?.click()}>Import palette…</button>
      <input ref={input} type="file" hidden accept=".json,application/json" onChange={(e) => {
        const file = e.target.files?.[0]
        e.target.value = ''
        void importFile(file)
      }} />
      <button className={shared.button} type="button" onClick={() => {
        choose('paper')
        setEdit(undefined)
        setConfirm(undefined)
        setError('')
        setMessage('App theme reset to Paper.')
      }}>Use Paper</button>
    </div>
    {confirm && <div className={styles.editor}>
      <p>Delete “{confirm.name}”? Monterrey will return to Paper if that palette is active.</p>
      <div className={styles.actions}>
        <button className={shared.button} type="button" onClick={() => remove(confirm)}>Delete this palette</button>
        <button className={shared.button} type="button" onClick={() => { setConfirm(undefined); themePicker.current?.focus() }}>Cancel</button>
      </div>
    </div>}
    {edit && draft && rating && <form className={styles.editor} onSubmit={apply}>
      <h4 className="t-section-title">{edit.imported ? 'Preview imported palette' : edit.existing ? 'Edit palette' : 'New palette'}</h4>
      <p>Preview changes here. They won’t change the app until you save and use this palette.</p>
      <div className={shared.fields}>
        <label>Palette name
          <input className={styles.name} type="text" required maxLength={48} value={draft.name}
            onChange={(e) => setEdit({ ...edit, draft: { ...draft, name: e.target.value } })} />
        </label>
        <label>Starting theme
          <select value={draft.base} onChange={(e) => {
            const base = e.target.value as BuiltinTheme
            setEdit({ ...edit, draft: { ...draft, base, colors: { ...appThemes[base].colors } } })
          }}>
            {presets.map(([id, { label }]) => <option key={id} value={id}>{label}</option>)}
          </select>
        </label>
      </div>
      <div className={styles.colors}>
        {(Object.entries(colors) as [keyof PaletteColors, string][]).map(([key, label]) => <label key={key}>
          {label}
          <input type="color" value={draft.colors[key]} onChange={(e) => {
            const value = e.target.value.toUpperCase()
            setEdit({ ...edit, draft: { ...draft, colors: { ...draft.colors, [key]: value } } })
          }} />
          <code>{draft.colors[key]}</code>
        </label>)}
      </div>
      <AppPreview colors={draft.colors} label={draft.name || appThemes[draft.base].label} moreContrast={moreContrast} />
      <p role="status">
        Text contrast {rating.window.toFixed(2)}:1 on the window and {rating.panels.toFixed(2)}:1 on panels.
        {!rating.pass && ' Choose a text colour that reaches 4.5:1 on both before saving.'}
        {rating.pass && changedAccent && ' The app adjusts the accent for legibility.'}
      </p>
      <div className={styles.actions}>
        <button className={shared.button} type="submit" disabled={!rating.pass || !draft.name.trim()}>Save and use palette</button>
        <button className={shared.button} type="button" onClick={() => setEdit({ ...edit, draft: edit.original })}>Revert changes</button>
        <button className={shared.button} type="button" onClick={cancel}>Discard preview</button>
      </div>
    </form>}
    {message && <p role="status">{message}</p>}
    {error && <p role="alert">{error}</p>}
  </>
}
