import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { ReadAloud, type AloudSource, type Said, type Speaker, type SpeakOptions, type Spoke } from './readAloud'

type Line = Said & { at: number }
const lines: Line[] = ['One.', 'Two.', 'Three.', 'Four.'].map((text, at) => ({ text, at }))

function book(change: Partial<AloudSource<Line>> = {}) {
  const shown: (string | undefined)[] = []
  const source: AloudSource<Line> = {
    language: 'en-GB',
    first: () => Promise.resolve(lines[0]),
    after: (said) => Promise.resolve(lines[said.at + 1]),
    before: (said) => Promise.resolve(lines[said.at - 1]),
    show: (said) => { shown.push(said?.text) },
    chapter: (said) => said.at < 2 ? 'a' : 'b',
    ...change,
  }
  return { source, shown }
}

/** Says a sentence when it's told to. */
function mouth() {
  const said: { text: string; options: SpeakOptions }[] = []
  let end: ((spoke: Spoke) => void) | undefined
  const speaker: Speaker = {
    voices: () => Promise.resolve([
      { id: 'cloud', name: 'Cloud', language: 'en-GB', network: true },
      { id: 'us', name: 'Ann', language: 'en-US', network: false },
      { id: 'gb', name: 'Bea', language: 'en-GB', network: false },
    ]),
    speak: ({ text }, options) => {
      said.push({ text, options })
      return new Promise((resolve) => { end = resolve })
    },
    stop: () => end?.('stopped'),
  }
  const settle = async () => { for (let i = 0; i < 20; i++) await Promise.resolve() }
  return { speaker, said, settle, finish: async () => { end?.('done'); await settle() } }
}

describe('reading aloud', () => {
  beforeEach(() => {
    const kept = new Map<string, string>()
    vi.stubGlobal('localStorage', { getItem: (key: string) => kept.get(key) ?? null, setItem: (key: string, value: string) => { kept.set(key, value) } })
  })
  afterEach(() => vi.unstubAllGlobals())

  it('says and marks each sentence, then stops with nothing marked', async () => {
    const { source, shown } = book(), { speaker, said, finish, settle } = mouth()
    const aloud = new ReadAloud(source, speaker)
    void aloud.start()
    await settle()
    expect(aloud.state).toMatchObject({ status: 'playing', voice: 'gb' })
    expect(aloud.state.voices.map(({ id }) => id)).toEqual(['us', 'gb'])
    for (let i = 0; i < lines.length; i++) await finish()
    expect(said.map(({ text }) => text)).toEqual(lines.map(({ text }) => text))
    expect(shown).toEqual([...lines.map(({ text }) => text), undefined])
    expect(aloud.state.status).toBe('off')
  })

  it('goes on from the sentence it was paused in, and steps while paused without talking', async () => {
    const { source, shown } = book(), { speaker, said, finish, settle } = mouth()
    const aloud = new ReadAloud(source, speaker)
    void aloud.start()
    await settle()
    await finish()
    aloud.pause()
    await settle()
    expect(aloud.state.status).toBe('paused')
    await aloud.step(1)
    expect(shown.at(-1)).toBe('Three.')
    expect(said).toHaveLength(2)
    aloud.toggle()
    await settle()
    expect(said.at(-1)?.text).toBe('Three.')
    await aloud.step(-1)
    await settle()
    expect(said.at(-1)?.text).toBe('Two.')
  })

  it('says the sentence again with a new speed or voice, and keeps both for the next book', async () => {
    const { source } = book(), { speaker, said, settle } = mouth()
    const aloud = new ReadAloud(source, speaker)
    void aloud.start()
    await settle()
    aloud.setSpeed(1.5)
    await settle()
    aloud.setVoice('us')
    await settle()
    expect(said.map(({ text, options }) => [text, options.speed, options.voice?.id]))
      .toEqual([['One.', 1, 'gb'], ['One.', 1.5, 'gb'], ['One.', 1.5, 'us']])
    const next = new ReadAloud(source, speaker)
    void next.start()
    await settle()
    expect(next.state).toMatchObject({ speed: 1.5, voice: 'us' })
  })

  it('pauses at the end of the chapter, ready for the next', async () => {
    const { source } = book(), { speaker, said, finish, settle } = mouth()
    const aloud = new ReadAloud(source, speaker)
    void aloud.start()
    await settle()
    aloud.setTimer('chapter')
    await finish()
    await finish()
    expect(aloud.state).toMatchObject({ status: 'paused', timer: undefined })
    expect(said).toHaveLength(2)
    aloud.toggle()
    await settle()
    expect(said.at(-1)?.text).toBe('Three.')
  })

  it('pauses after its minutes', async () => {
    vi.useFakeTimers()
    try {
      const { source } = book(), { speaker, settle } = mouth()
      const aloud = new ReadAloud(source, speaker)
      void aloud.start()
      await settle()
      aloud.setTimer(5)
      vi.advanceTimersByTime(5 * 60_000 - 1)
      expect(aloud.state.status).toBe('playing')
      vi.advanceTimersByTime(1)
      expect(aloud.state).toMatchObject({ status: 'paused', timer: undefined })
    } finally {
      vi.useRealTimers()
    }
  })

  it('says why when there is nothing to read, or only voices that need a network', async () => {
    const { speaker, settle } = mouth()
    const empty = new ReadAloud(book({ first: () => Promise.resolve(undefined) }).source, speaker)
    await empty.start()
    expect(empty.state).toMatchObject({ status: 'off', error: 'There are no words to read from here on.' })
    const cloud = new ReadAloud(book().source, { ...speaker, voices: async () => (await speaker.voices()).slice(0, 1) })
    await cloud.start()
    await settle()
    expect(cloud.state.error).toMatch(/no voice of its own/)
  })
})
