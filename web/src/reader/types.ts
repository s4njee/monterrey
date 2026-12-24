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
  /** Synced reading settings in effect now (page theme, warmth, type, layout). */
  reading: ReadingSettings
  /** The settings as chosen, for the settings panel: a schedule changes [reading] by time of day (B3.8). */
  chosenReading: ReadingSettings
  setReading: (change: Partial<ReadingSettings>) => void
  /** Whether changes stay with this book (B3.6); missing on the desktop, which always asks which. */
  bookOnly?: { on: boolean; change: (on: boolean) => void }
  pageThemeScope?: { overridden: boolean; reset: () => void }
  typography?: TypographyControlProps
  applyReadingPreset?: (patch: TypePatch) => void
  /** Back to the default settings (backlog R1.4). */
  resetReading: () => void
  /** Whether every setting follows the defaults (nothing to reset). */
  readingIsDefault: boolean
  /** How many settings Reset would change: it asks first above three (B3.2). */
  readingChosen?: number
  /** An admin can have the server read a scan's text (B6.8). */
  isAdmin: boolean
  /** Whether the app is showing its dark theme (decides Auto pages). */
  appDark: boolean
}
