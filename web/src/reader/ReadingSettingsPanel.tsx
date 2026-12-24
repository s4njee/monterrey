// Reading settings ("Aa"), shown as a sidebar on wide windows and a bottom sheet
// otherwise (backlog R1). Order, most used first: text size, font, margins,
// page colour, page turns, Customize, Reset.
import { useId, useState, type CSSProperties, type ReactNode } from 'react'
import { PagePalettePreview } from './PagePalettePreview'
import { PageColorsWindow } from './PageColorControls'
import { serverFontFamily, useServerFonts } from './serverFonts'
import { TypographyControls, type TypographyControlProps } from './TypographyControls'
import { ReadingPresets } from './ReadingPresets'
import type { TypePatch } from './typography'
import type { LocalFont } from './localFonts'
import { radioKeys } from './radioKeys'
import { fonts, fontStack, kelvin, margins, noBookFont, pagePalette, pageThemes, presets, resetAsksAbove, textSizes, type MarginChoice, type ReadingSettings } from './readingSettings'
import { readingRanges } from './readingDefaults'
import styles from './reader.module.css'

/** A page with lines: wider lines for narrower margins. */
function MarginIcon({ choice }: { choice: MarginChoice }) {
  const inset = { minimal: 1, slim: 2, narrow: 3, normal: 6, wide: 9 }[choice]
  return <svg viewBox="0 0 28 34" width="28" height="34" aria-hidden="true">
    <rect x="0.5" y="0.5" width="27" height="33" rx="3" fill="none" stroke="currentColor" opacity="0.5" />
    {[8, 13, 18, 23].map((y) => <line key={y} x1={inset} x2={28 - inset} y1={y} y2={y} stroke="currentColor" strokeWidth="2" strokeLinecap="round" />)}
  </svg>
}

const spacings = [
  { key: 'paragraphSpacing', label: 'Paragraph spacing', step: 0.1 },
  { key: 'letterSpacing', label: 'Letter spacing', step: 0.01 },
  { key: 'wordSpacing', label: 'Word spacing', step: 0.02 },
] as const

export function ReadingSettingsPanel({ settings: s, update, reset, isDefault, appDark, children, type = true, pageScope, typography, formatNote,
  applyPreset, managed, bookFont, chosen = 0, bookOnly }: {
  settings: ReadingSettings
  update: (change: Partial<ReadingSettings>) => void
  /** Back to the defaults (R1.4); omitted where there's nothing to reset. */
  reset?: () => void
  isDefault?: boolean
  appDark: boolean
  /** Format-specific options (e.g. comic layout), shown after the page colours. */
  children?: ReactNode
  /** False for comics: no type, size or text layout options. */
  type?: boolean
  pageScope?: { overridden: boolean; reset: () => void }
  typography?: TypographyControlProps
  formatNote?: string
  applyPreset?: (patch: TypePatch) => void
  managed?: LocalFont[]
  /** False when the book names no font: Book's own is greyed out (B3.1). */
  bookFont?: boolean
  /** Whether changes stay with this book (B3.6); missing where there's no choice. */
  bookOnly?: { on: boolean; change: (on: boolean) => void }
  /** How many settings Reset would change: it asks first above three (B3.2). */
  chosen?: number
}) {
  // What waits for a yes: Reset, or giving up the book's own settings.
  const [confirm, setConfirm] = useState<'reset' | 'book'>()
  const ask = (what: 'reset' | 'book', act: () => void) => chosen > resetAsksAbove ? setConfirm(what) : act()
  const own = bookOnly?.on
  const stopOwn = () => bookOnly?.change(false)
  const noOwnFont = bookFont === false
  // Fonts an admin uploaded (B3.9), after the bundled ones.
  const serverFonts = useServerFonts() ?? []
  const size = s.textSize + 1
  const scopeHint = useId()
  const noFontHint = useId()
  const presetsLabel = useId()
  const scheduleHint = useId()
  // A schedule sets the page colour and warmth (B3.8), except a book's own.
  const scheduled = !!s.themeSchedule && !own
  const [colorsOpen, setColorsOpen] = useState(false)
  return <div className={styles.settingsPanel}>
    {formatNote && <p className="t-caption">{formatNote}</p>}
    {bookOnly && <div className={styles.bookOnly}>
      <label className={styles.check}><input type="checkbox" role="switch" data-setting="book-only" checked={own}
        onChange={(e) => { if (e.target.checked) { setConfirm(undefined); bookOnly.change(true) } else ask('book', stopOwn) }} />
        Use for this book only</label>
      {own && <p className="t-caption">Changes stay with this book, on all your devices. Other books keep your settings.</p>}
    </div>}
    {typography && <TypographyControls {...typography} />}
    {type && !typography && <>
      <div className={styles.sizeStepper} role="group" aria-label={`Text size, ${size} of ${textSizes}`}>
        <button type="button" aria-label="Smaller text" disabled={s.textSize === 0}
          onClick={() => update({ textSize: s.textSize - 1 })} style={{ fontSize: 15 }}>A</button>
        <span className={styles.dots} aria-hidden="true">
          {Array.from({ length: textSizes }, (_, i) => <span key={i} data-on={i <= s.textSize || undefined} />)}
        </span>
        <button type="button" aria-label="Larger text" disabled={s.textSize === textSizes - 1}
          onClick={() => update({ textSize: s.textSize + 1 })} style={{ fontSize: 24 }}>A</button>
      </div>

      <div className={styles.fontList} role="radiogroup" aria-label="Font" onKeyDown={radioKeys}>
        {fonts.map((f) => {
          const off = f.id === 'publisher' && noOwnFont
          return <button key={f.id} type="button" role="radio" aria-checked={s.font === f.id}
            tabIndex={s.font === f.id ? 0 : -1} style={{ fontFamily: f.family && fontStack(f.family) } as CSSProperties}
            disabled={off} aria-describedby={off ? noFontHint : undefined} title={off ? noBookFont : undefined}
            onClick={() => update({ font: f.id })}>
            {f.label}
          </button>
        })}
        {serverFonts.map((f) => {
          const id = `server:${f.id}` as const
          return <button key={id} type="button" role="radio" aria-checked={s.font === id} data-font={id}
            tabIndex={s.font === id ? 0 : -1} style={{ fontFamily: `"${serverFontFamily(f.id)}", serif` }}
            onClick={() => update({ font: id })}>
            {f.family}
          </button>
        })}
      </div>
      {noOwnFont && <p id={noFontHint} className="t-caption">{noBookFont}</p>}

      <div className={styles.marginChoices} role="radiogroup" aria-label="Margins" onKeyDown={radioKeys}>
        {margins.map((m) => <button key={m.id} type="button" role="radio" aria-checked={s.margins === m.id} tabIndex={s.margins === m.id ? 0 : -1}
          onClick={() => update({ margins: m.id })}>
          <MarginIcon choice={m.id} />
          <span>{m.label}</span>
        </button>)}
      </div>
    </>}

    {pageScope && <div className={styles.pageScope}>
      <span id={scopeHint}>Page colour · {pageScope.overridden ? 'This book' : 'Reading default'}</span>
      <button type="button" className={styles.control} disabled={!pageScope.overridden} onClick={pageScope.reset}>
        Use reading default
      </button>
    </div>}
    <div className={styles.swatches} role="radiogroup" aria-label="Page colour"
      aria-describedby={scheduled ? scheduleHint : pageScope ? scopeHint : undefined} onKeyDown={radioKeys}>
      {pageThemes.map((t) => {
        const palette = pagePalette(t.id, appDark, 0, s.pageColors)
        const label = pageScope && t.id === 'auto' ? 'Follow app' : t.label
        const split = t.id === 'auto' && !pageScope
        return <button key={t.id} type="button" role="radio" aria-label={label} aria-checked={s.pageTheme === t.id}
          tabIndex={s.pageTheme === t.id ? 0 : -1} disabled={scheduled}
          className={styles.swatch} onClick={() => update({ pageTheme: t.id })}
          title={t.id === 'auto' ? 'Follows the app’s light or dark theme' : undefined}>
          <span className={`${styles.swatchFace} ${split ? styles.swatchAuto : ''}`}
            aria-hidden="true" style={split ? undefined : { background: palette.bg, color: palette.ink }}>Aa</span>
          <span className={styles.swatchLabel}>{label}</span>
        </button>
      })}
    </div>

    <label className={styles.warmth}>
      <span className={styles.rowLabel}><span>Warmth</span><span>{s.warmth === 0 ? 'Off' : `${kelvin(s.warmth)}K`}</span></span>
      <input type="range" data-setting="warmth" min={0} max={1} step={0.05} value={s.warmth} disabled={scheduled}
        aria-valuetext={s.warmth === 0 ? 'Off' : `${kelvin(s.warmth)} Kelvin`}
        onInput={(e) => update({ warmth: Number(e.currentTarget.value) })} />
    </label>

    {scheduled && <p id={scheduleHint} className="t-caption">Your schedule sets the page colour and warmth by time of day.</p>}
    <button type="button" className={styles.control} data-open="page-colours" aria-haspopup="dialog"
      onClick={() => setColorsOpen(true)}>Custom colours and schedule…</button>
    {colorsOpen && <PageColorsWindow settings={s} scheduled={scheduled} update={update} close={() => setColorsOpen(false)} />}

    {pageScope && <PagePalettePreview theme={s.pageTheme} appDark={appDark} warmth={s.warmth} surroundOnly={!type} colors={s.pageColors} />}

    {children}

    {type && <>
      <div className={styles.segmented} role="radiogroup" aria-label="Layout" onKeyDown={radioKeys}>
        {(['paged', 'scroll'] as const).map((layout) => <button key={layout} type="button" role="radio"
          aria-checked={s.layout === layout} tabIndex={s.layout === layout ? 0 : -1} onClick={() => update({ layout })}>
          {layout === 'paged' ? 'Page turns' : 'Scroll'}
        </button>)}
      </div>

      {!typography && <details className={styles.more}>
        <summary>Customize</summary>
        <label className={styles.option}>Line spacing <span>{s.lineHeight.toFixed(1)}</span>
          <input type="range" min={1.2} max={2.2} step={0.1} value={s.lineHeight}
            onChange={(e) => update({ lineHeight: Number(e.target.value) })} />
        </label>
        <label className={styles.check}><input type="checkbox" checked={s.justify}
          onChange={(e) => update({ justify: e.target.checked })} /> Justify text</label>
        <label className={styles.check}><input type="checkbox" checked={s.hyphens}
          onChange={(e) => update({ hyphens: e.target.checked })} /> Hyphenation</label>
        {spacings.map(({ key, label, step }) => <label key={key} className={styles.option}>{label}
          <span>{s[key] ? `${s[key].toFixed(2)} em` : 'Book’s own'}</span>
          <input type="range" data-setting={key} min={readingRanges[key][0]} max={readingRanges[key][1]} step={step} value={s[key]}
            aria-valuetext={s[key] ? `${s[key].toFixed(2)} em` : 'Book’s own'}
            onChange={(e) => update({ [key]: Number(e.target.value) })} />
        </label>)}
        <p className="t-caption" data-note="publisher-styles">
          A book’s own styles can’t be switched off in the browser, so its headings, emphasis and some spacing stay as the
          book sets them. The app can switch them off.
        </p>
      </details>}

      {!typography && <div className={styles.presets} role="group" aria-labelledby={presetsLabel}>
        <span id={presetsLabel} className={styles.rowLabel}>Presets</span>
        {presets.map((p) => <button key={p.id} type="button" className={styles.control} data-preset={p.id}
          onClick={() => update(p.values)}>{p.name}</button>)}
      </div>}
    </>}

    {applyPreset && <ReadingPresets settings={s} managed={managed} applyBook={applyPreset}
      surface={type ? 'epub' : typography?.transcript ? 'transcript' : 'artwork'} />}
    {reset && !confirm && <button type="button" className={styles.resetButton} disabled={isDefault}
      onClick={() => ask('reset', reset)}>
      {own ? 'Reset to your settings' : 'Reset to defaults'}
    </button>}
    {reset && confirm && <div className={styles.confirmReset} role="alertdialog" aria-label={own ? 'Reset to your settings?' : 'Reset to defaults?'}>
      <p>{own ? `Reset this book’s ${chosen} settings to yours?` : `Reset ${chosen} reading settings to their defaults?`}</p>
      <button type="button" className={styles.resetButton} autoFocus onClick={() => { setConfirm(undefined); (confirm === 'book' ? stopOwn : reset)() }}>Reset</button>
      <button type="button" className={styles.resetButton} onClick={() => setConfirm(undefined)}>{own ? 'Keep this book’s settings' : 'Keep my settings'}</button>
    </div>}
  </div>
}
