import type { BookDetail, ReadingLocator } from '../api'
import type { BrowserProgress, Resume } from './progress'
import type { ReadingSettings } from './readingSettings'
import type { TypographyControlProps } from './TypographyControls'
import type { TypePatch } from './typography'

export type ReaderStart = { chapter?: string; page?: number; restart: boolean; notes: boolean; locator?: ReadingLocator }

export type BookReaderView = {
  book: BookDetail
  start: ReaderStart
  back: string
  progress: BrowserProgress
  initial?: ReadingLocator
  offer?: Resume['offer']
  resolve: (jumped: boolean) => void
  /** Synced reading settings (page theme, warmth, type, layout). */
  reading: ReadingSettings
  setReading: (change: Partial<ReadingSettings>) => void
  pageThemeScope?: { overridden: boolean; reset: () => void }
  typography?: TypographyControlProps
  applyReadingPreset?: (patch: TypePatch) => void
  /** Back to the default settings (backlog R1.4). */
  resetReading: () => void
  /** Whether every setting follows the defaults (nothing to reset). */
  readingIsDefault: boolean
  /** Whether the app is showing its dark theme (decides Auto pages). */
  appDark: boolean
}
