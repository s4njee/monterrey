// GENERATED from design/reading-settings.json by tools/gen_tokens.dart. Do not edit.

/** Settings format: v2 stores only the values a reader chose. */
export const readingVersion = 2
/** Body text size per step, in px at the browser default (16 px = 1.0). */
export const textSizePx = [13, 14, 15.5, 17, 19, 21, 23.5, 26, 29, 32.5, 36] as const
export const basePx = 16
export const designPx = 19
/** Target characters per line for each margin choice. */
export const marginChars = { minimal: 120, slim: 95, narrow: 80, normal: 66, wide: 55 } as const
/** The space beside the text for each margin choice, as a factor of the reader's standard gutter. */
export const marginGutters = { minimal: 0.25, slim: 0.5, narrow: 1, normal: 1, wide: 1 } as const
export const readingDefaults = { pageTheme: 'auto', warmth: 0, font: 'literata', layout: 'paged', lineHeight: 1.65, margins: 'narrow', justify: true, hyphens: true, publisherStyles: false } as const
export const readingChoices = { pageTheme: ['auto', 'paper', 'sepia', 'dusk', 'night'], font: ['literata', 'newsreader', 'sourceSerif', 'atkinson', 'publisher'], layout: ['paged', 'scroll'], margins: ['minimal', 'slim', 'narrow', 'normal', 'wide'] } as const
export const readingRanges = { warmth: [0, 1], lineHeight: [1.2, 2.2] } as const
/** The M5 (v1) format, for migrating stored settings. */
export const v1 = {
  defaults: { pageTheme: 'auto', warmth: 0, textSize: 3, font: 'literata', layout: 'paged', lineHeight: 1.65, margins: 1, justify: true, hyphens: true, publisherStyles: false },
  textScales: [0.9, 1, 1.1, 1.1875, 1.32, 1.48, 1.68],
  margins: ['narrow', 'normal', 'wide', 'wide'],
} as const
