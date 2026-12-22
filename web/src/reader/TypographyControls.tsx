import { useState, type CSSProperties } from 'react'
import { fontFamily, fonts, fontStack, margins, noBookFont } from './readingSettings'
import { marginChars } from './readingDefaults'
import { GoogleFontPicker } from './GoogleFontPicker'
import { useLocalFont, type LocalFont } from './localFonts'
import {
  desktopSizes, steppedSize, typeMeasure, typeRanges, type DesktopTypography, type TypeChange, type TypePatch, type TypeRange,
} from './typography'
import styles from './typography.module.css'

export type TypographyControlProps = {
  type: DesktopTypography
  saved: TypePatch
  change: (patch: TypeChange) => void
  transcript?: boolean
  managed?: LocalFont[]
  /** False when the book names no font: Book's own is greyed out (B3.1). */
  bookFont?: boolean
}

export function TypeSizeControls({ size, change, canReset }: {
  size: number; change: TypographyControlProps['change']; canReset: boolean
}) {
  return <div className={styles.row} role="group" aria-label={`Text size, ${size} pixels`}>
    <button type="button" aria-label="Smaller text" disabled={size <= desktopSizes[0]} onClick={() => change({ size: steppedSize(size, -1) })}>−</button>
    <label>Text size
      <select data-setting="text-size" value={size} onChange={(event) => change({ size: Number(event.currentTarget.value) })}>
        {desktopSizes.map((size) => <option key={size} value={size}>{size} px</option>)}
      </select>
    </label>
    <button type="button" aria-label="Larger text" disabled={size >= desktopSizes[desktopSizes.length - 1]}
      onClick={() => change({ size: steppedSize(size, 1) })}>+</button>
    <button type="button" disabled={!canReset} onClick={() => change({ size: null })}>Reset text size</button>
  </div>
}

function previewStyle(type: DesktopTypography, managedFamily?: string): CSSProperties {
  const family = managedFamily ?? fontFamily(type.font as Parameters<typeof fontFamily>[0])
  return {
    fontSize: `${type.size}px`, lineHeight: type.lineHeight, maxWidth: `${typeMeasure(type)}ch`,
    paddingInline: `min(${type.padding}px, 12%)`,
    letterSpacing: `${type.letter ?? 0}em`, wordSpacing: `${type.word ?? 0}em`,
    fontFamily: family ? fontStack(family) : undefined,
    textAlign: type.justify ? 'justify' : 'start',
  }
}

export function TypographyControls({ type, saved, change, transcript, managed, bookFont }: TypographyControlProps) {
  const [draft, setDraft] = useState<Partial<Record<TypeRange, number>>>({})
  const [open, setOpen] = useState(false)
  const publisher = !transcript && type.mode === 'publisher'
  const localPreview = useLocalFont(open && !publisher && !transcript ? type.font : undefined)
  const ranges: TypeRange[] = transcript ? ['lineHeight', 'measure', 'padding']
    : ['lineHeight', 'paragraph', 'letter', 'word', 'measure', 'padding']
  const dirty = Object.keys(draft).length > 0
  const sample = { ...type, ...draft }
  return <div className={styles.controls}>
    <TypeSizeControls size={type.size} change={change} canReset={saved.size !== undefined} />
    {!transcript && <div className={styles.fields}>
      <label>Typography mode
        <select data-setting="typography-mode" value={type.mode} onChange={(event) =>
          change({ mode: event.currentTarget.value as DesktopTypography['mode'] })}>
          <option value="reader">Reader typography</option>
          <option value="publisher">Publisher typography</option>
        </select>
      </label>
      <label>Font
        <select data-setting="font" value={type.font} disabled={publisher}
          onChange={(event) => change({ font: event.currentTarget.value })}>
          {fonts.map((font) => font.id === 'publisher' && bookFont === false
            ? <option key={font.id} value={font.id} disabled>{font.label} (none in this book)</option>
            : <option key={font.id} value={font.id}>{font.label}</option>)}
          {managed?.map((font) => <option key={font.id} value={font.id}>{font.name} ({font.source === 'google' ? 'Google Fonts' : 'local'})</option>)}
          {!fonts.some((font) => font.id === type.font) && !managed?.some((font) => font.id === type.font) &&
            <option value={type.font}>Unavailable local font · fallback</option>}
        </select>
      </label>
      {managed && <GoogleFontPicker installed={managed} font={publisher ? '' : type.font}
        choose={(font) => change({ font, mode: 'reader' })} />}
      {bookFont === false && <p>{noBookFont}</p>}
      <p>{publisher
        ? 'Keep the book’s font, spacing, alignment and hyphenation. Text size, page width and padding still work.'
        : 'Override selected text properties. Headings, emphasis, links and other publisher styling remain. Some languages and vertical layouts limit which overrides apply.'}</p>
    </div>}
    <label>Margins
      <select data-setting="margins" value={type.measure === undefined || type.measure === marginChars[type.margins] ? type.margins : 'custom'}
        onChange={(event) => {
          const value = event.currentTarget.value
          if (value !== 'custom') {
            const preset = value as DesktopTypography['margins']
            change({ margins: preset, measure: marginChars[preset] })
          }
        }}>
        {margins.map((margin) => <option key={margin.id} value={margin.id}>{margin.label}</option>)}
        {type.measure !== undefined && <option value="custom">Custom width</option>}
      </select>
    </label>
    <details open={open} onToggle={(event) => setOpen(event.currentTarget.open)}>
      <summary>Customize</summary>
      {!transcript && <div className={styles.options}>
        <label>Alignment
          <select data-setting="justify" value={type.justify ? 'justify' : 'start'} disabled={publisher}
            onChange={(event) => change({ justify: event.currentTarget.value === 'justify' })}>
            <option value="start">Start</option>
            <option value="justify">Justified</option>
          </select>
        </label>
        <label><input type="checkbox" data-setting="hyphens" checked={type.hyphens} disabled={publisher}
          onChange={(event) => change({ hyphens: event.currentTarget.checked })} /> Hyphenation by book language</label>
      </div>}
      <p>Try adjustments in the sample, then apply them to the text. Reset an adjustment to inherit its default.</p>
      {ranges.map((key) => {
        const { min, max, step, label, unit } = typeRanges[key]
        const source = key === 'measure' ? typeMeasure(type) : type[key]
        const value = draft[key] ?? source ?? min
        const disabled = publisher && key !== 'measure' && key !== 'padding'
        return <div className={styles.range} key={key}>
          <label>{label} <small>{source === undefined && draft[key] === undefined ? 'Book default' : `${value} ${unit}`}</small>
            <input data-setting={key === 'lineHeight' ? 'line-spacing' : key} type="range"
              min={min} max={max} step={step} value={value} disabled={disabled}
              onInput={(event) => {
                const value = Number(event.currentTarget.value)
                setDraft((current) => ({ ...current, [key]: value }))
              }} />
          </label>
          <button type="button" aria-label={`Reset ${label.toLowerCase()}`} disabled={disabled || (saved[key] === undefined && draft[key] === undefined)}
            onClick={() => {
              const next = { ...draft }
              delete next[key]
              setDraft(next)
              if (saved[key] !== undefined) change({ [key]: null })
            }}>Reset</button>
        </div>
      })}
      <figure className={styles.preview} aria-label="Typography preview">
        <figcaption>Typography preview</figcaption>
        <div style={previewStyle(sample, localPreview?.family)}>
          <p>On a bright morning, the reader opened a new book.</p>
          <p style={{ marginBlockStart: `${sample.paragraph ?? 0.75}em` }}><em>A second paragraph</em> shows the space between lines and words.</p>
        </div>
      </figure>
      <div className={styles.row}>
        <button type="button" disabled={!dirty} onClick={() => {
          change(publisher ? { measure: draft.measure, padding: draft.padding } : draft)
          setDraft({})
        }}>Apply adjustments</button>
        <button type="button" disabled={!dirty} onClick={() => setDraft({})}>Discard preview</button>
      </div>
    </details>
  </div>
}
