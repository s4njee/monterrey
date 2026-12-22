import type { CSSProperties } from 'react'
import { contrastingInk, mixColor } from '../colors'
import { pagePalette, type PageColors, type PageTheme } from './readingSettings'
import styles from './reader.module.css'

export function PagePalettePreview({ theme, appDark, warmth, surroundOnly, colors }: {
  theme: PageTheme; appDark: boolean; warmth: number; surroundOnly?: boolean; colors?: PageColors
}) {
  const palette = pagePalette(theme, appDark, warmth, colors)
  const mark = mixColor(palette.bg, palette.isDark ? '#E0A04A' : '#B4532A', 0.30)
  return <figure className={styles.pagePalettePreview} aria-label="Page colour preview" style={{
    '--preview-paper': palette.bg, '--preview-ink': palette.ink,
    '--preview-mark': mark, '--preview-mark-ink': contrastingInk(mark),
  } as CSSProperties}>
    <figcaption>Page preview · {theme === 'auto' ? `Follow app (${palette.label})` : palette.label}</figcaption>
    <p>The quietest shelf held <span className={styles.sampleLink}>a familiar story</span> and <mark>a new discovery</mark>.</p>
    {surroundOnly && <small>Fixed pages and artwork keep their original colours. This changes the surround and any PDF Page text.</small>}
  </figure>
}
