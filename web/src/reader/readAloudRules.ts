// What read aloud says and with which voice (backlog B15.5). The app has the same
// (app/lib/reader/read_aloud_rules.dart); the cases are in design/read-aloud.json.
import { sentenceStop } from './sentence'

export const speeds = [0.5, 0.75, 1, 1.25, 1.5, 1.75, 2, 2.5, 3]
/** Minutes until it stops by itself. */
export const timers = [5, 10, 15, 30, 45, 60]
export const maxSentence = 400

export type Voice = {
  id: string
  name: string
  language: string
  /** Its speech is made elsewhere, so the text would leave the device. */
  network: boolean
}

export type Span = { start: number; end: number }

const stop = new RegExp(sentenceStop, 'gu')
const says = /[\p{L}\p{N}]/u

/** The words as they are spoken, or nothing when there are none. */
export function speakable(text: string) {
  return says.test(text) ? text.replace(/\u00AD/gu, '').replace(/\s+/gu, ' ').trim() : ''
}

/** Where each sentence of [text] starts and ends, without the space around it. */
export function sentencesOf(text: string): Span[] {
  const found: Span[] = []
  const add = (start: number, end: number) => {
    while (start < end && /\s/u.test(text[start])) start++
    while (end > start && /\s/u.test(text[end - 1])) end--
    while (end - start > maxSentence) {
      const part = text.slice(start, start + maxSentence)
      const pause = Math.max(...[', ', '; ', ': ', '、', '，', '— '].map((mark) => part.lastIndexOf(mark)))
      const space = part.lastIndexOf(' ')
      const cut = pause > maxSentence / 3 ? pause + 1 : space > 0 ? space : maxSentence - (/[\uD800-\uDBFF]$/u.test(part) ? 1 : 0)
      if (says.test(text.slice(start, start + cut))) found.push({ start, end: start + cut })
      start += cut
      while (start < end && /\s/u.test(text[start])) start++
    }
    if (end > start && says.test(text.slice(start, end))) found.push({ start, end })
  }
  let start = 0
  for (const match of text.matchAll(stop)) {
    const end = match.index + match[0].length
    // “Stop!” he said.
    if (/^\s*\p{Ll}/u.test(text.slice(end, end + 40))) continue
    add(start, end)
    start = end
  }
  add(start, text.length)
  return found
}

const parts = (language: string) => language.toLowerCase().split(/[-_]/u)

/** The device's own voices for a book in [language], or all of them when it has none. */
export function offeredVoices<V extends Voice>(voices: V[], language?: string | null): V[] {
  const own = voices.filter((voice) => !voice.network)
  const spoken = language ? own.filter((voice) => parts(voice.language)[0] === parts(language)[0]) : []
  return spoken.length ? spoken : own
}

/** [saved], or the voice of the book's own country, or else of the device's. */
export function chosenVoice<V extends Voice>(
  voices: V[], language?: string | null, saved?: string | null, device?: string | null,
): V | undefined {
  const offered = offeredVoices(voices, language)
  const country = (tag?: string | null) => tag ? parts(tag).join('-') : ''
  const of = (tag?: string | null) => offered.find((voice) => country(voice.language) === country(tag))
  return offered.find((voice) => voice.id === saved) ?? of(language) ?? of(device) ?? offered[0]
}
