import { describe, expect, it } from 'vitest'
import shared from '../../../design/read-aloud.json'
import { chosenVoice, maxSentence, offeredVoices, sentencesOf, speakable, speeds, timers } from './readAloudRules'

const cut = (text: string) => sentencesOf(text).map(({ start, end }) => text.slice(start, end))

it('has the shared choices', () => {
  expect({ speeds, timers, maxSentence }).toEqual({ speeds: shared.speeds, timers: shared.timers, maxSentence: shared.maxSentence })
})

describe('sentences', () => {
  it.each(shared.sentences)('$name', ({ text, sentences }) => { expect(cut(text)).toEqual(sentences) })

  it('splits a long one where it pauses, and loses nothing', () => {
    const text = `${'the lamp was lit, and the sea was calm '.repeat(30)}at last.`
    const pieces = cut(text)
    expect(pieces.length).toBeGreaterThan(2)
    for (const piece of pieces) expect(piece.length).toBeLessThanOrEqual(maxSentence)
    expect(pieces.slice(0, -1).every((piece) => piece.endsWith(','))).toBe(true)
    expect(pieces.join(' ')).toBe(text)
  })

  it('splits one without spaces', () => { expect(cut('灯'.repeat(900)).join('')).toBe('灯'.repeat(900)) })
})

it.each(shared.speakable)('speaks: $name', ({ text, speak }) => { expect(speakable(text)).toBe(speak) })

it.each(shared.offered)('offers: $name', ({ language, offered }) => {
  expect(offeredVoices(shared.voices, language).map(({ id }) => id)).toEqual(offered)
})

it.each(shared.chosen)('chooses: $name', ({ language, saved, device, voice }: { language: string; saved: string | null; device?: string; voice: string }) => {
  expect(chosenVoice(shared.voices, language, saved, device)?.id).toBe(voice)
})
