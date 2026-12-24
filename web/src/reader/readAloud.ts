// Reads a book aloud, sentence by sentence (backlog B15.5): each one is marked, and the pages turn to
// it. Where the words come from is an AloudSource (epubAloud.ts, pdfAloud.ts), what says them is a
// Speaker. The rules it shares with the app are in readAloudRules.ts.
import { chosenVoice, offeredVoices, speeds, type Voice } from './readAloudRules'

export type Said = {
  /** As it's spoken. */
  text: string
  /** The book's own recording of it (B15.6), instead of a voice. */
  clip?: { src: string; begin: number; end: number }
}

// Methods, so that a reader can hold any book's source as an AloudSource<Said>.
export type AloudSource<S extends Said = Said> = {
  language?: string
  /** The book has its own narration, so there's no voice to choose. */
  narrated?: boolean
  /** The first sentence on the page being shown. */
  first(): Promise<S | undefined>
  after(said: S): Promise<S | undefined>
  before(said: S): Promise<S | undefined>
  /** Marks the sentence and turns to its page; nothing takes the mark away. */
  show(said: S | undefined): Promise<void> | void
  /** The voice has got to this far through the sentence, from 0 to 1. */
  reached?(said: S, through: number): void
  /** Which chapter it's in, for stopping at the end of one. */
  chapter(said: S): unknown
}

export type Spoke = 'done' | 'stopped'
export type SpeakOptions = { voice?: Voice; speed: number; language?: string; reached: (through: number) => void }
export type Speaker = {
  voices: () => Promise<Voice[]>
  /** Says it, until its end or stop(). Fails when nothing can be heard. */
  speak: (said: Said, options: SpeakOptions) => Promise<Spoke>
  stop: () => void
  /** Nothing more will be said. */
  close?: () => void
}

export type SleepTimer = number | 'chapter' | undefined
export type AloudState = {
  status: 'off' | 'playing' | 'paused'
  narrated: boolean
  voices: Voice[]
  voice?: string
  speed: number
  timer: SleepTimer
  error: string
}

type Saved = { speed: number; voices: Record<string, string> }
const key = 'monterrey.read-aloud'

function saved(): Saved {
  try {
    const value = JSON.parse(localStorage.getItem(key) ?? '{}') as Partial<Saved>
    return { speed: speeds.includes(value.speed as number) ? value.speed as number : 1, voices: { ...value.voices } }
  } catch {
    return { speed: 1, voices: {} }
  }
}

const tongue = (language?: string) => language?.toLowerCase().split(/[-_]/u)[0] ?? ''

export class ReadAloud<S extends Said = Said> {
  #source: AloudSource<S>
  #speaker: Speaker
  #changed: () => void
  #run = 0
  #at: S | undefined
  #all: Voice[] = []
  #kept = saved()
  #clock: ReturnType<typeof setTimeout> | undefined
  state: AloudState

  constructor(source: AloudSource<S>, speaker: Speaker, changed: () => void = () => {}) {
    this.#source = source
    this.#speaker = speaker
    this.#changed = changed
    this.state = {
      status: 'off', narrated: !!source.narrated, voices: [], speed: this.#kept.speed, timer: undefined, error: '',
    }
  }

  #set(change: Partial<AloudState>) {
    this.state = { ...this.state, ...change }
    this.#changed()
  }

  get #voice() { return this.#all.find((voice) => voice.id === this.state.voice) }

  /** Starts at the page being shown. */
  async start() {
    const run = ++this.#run
    this.#speaker.stop()
    this.#at = undefined
    this.#set({ status: 'playing', error: '' })
    try {
      if (!this.#source.narrated) {
        this.#all = await this.#speaker.voices()
        if (run !== this.#run) return
        const language = this.#source.language
        const voice = chosenVoice(this.#all, language, this.#kept.voices[tongue(language)], navigator.language)
        this.#set({ voices: offeredVoices(this.#all, language), voice: voice?.id })
        if (!voice) throw new Error('This device has no voice of its own. Add one in its speech settings.')
      }
      const first = await this.#source.first()
      if (run !== this.#run) return
      if (!first) throw new Error('There are no words to read from here on.')
      await this.#play(first)
    } catch (error) {
      if (run === this.#run) this.stop((error as Error).message)
    }
  }

  async #play(from: S) {
    const run = ++this.#run
    const here = () => run === this.#run
    this.#set({ status: 'playing', error: '' })
    let said: S | undefined = from
    while (said) {
      const now: S = said
      this.#at = now
      await this.#source.show(now)
      if (!here()) return
      const spoke = await this.#speaker.speak(now, {
        voice: this.#voice, speed: this.state.speed, language: this.#source.language,
        reached: (through) => { if (here()) this.#source.reached?.(now, through) },
      })
      if (!here() || spoke === 'stopped') return
      said = await this.#source.after(now)
      if (!here()) return
      if (said && this.state.timer === 'chapter' && this.#source.chapter(said) !== this.#source.chapter(now)) {
        this.#at = said
        this.#set({ timer: undefined })
        this.pause()
        return
      }
    }
    this.stop()
  }

  #resume(said = this.#at) {
    if (!said) return
    this.#speaker.stop()
    void this.#play(said).catch((error: Error) => { this.stop(error.message) })
  }

  /** Stops talking and keeps the place. Going on says the sentence again from its start. */
  pause() {
    if (this.state.status !== 'playing') return
    this.#run++
    this.#speaker.stop()
    this.#set({ status: 'paused' })
  }

  toggle() {
    if (this.state.status === 'playing') this.pause()
    else if (this.state.status === 'paused' && this.#at) this.#resume()
    else void this.start()
  }

  async step(by: 1 | -1) {
    const at = this.#at
    if (!at || this.state.status === 'off') return
    const playing = this.state.status === 'playing', run = ++this.#run
    this.#speaker.stop()
    try {
      const next = await (by > 0 ? this.#source.after(at) : this.#source.before(at)) ?? at
      if (run !== this.#run) return
      this.#at = next
      if (playing) this.#resume()
      else await this.#source.show(next)
    } catch (error) {
      if (run === this.#run) this.stop((error as Error).message)
    }
  }

  stop(error = '') {
    this.#run++
    clearTimeout(this.#clock)
    this.#speaker.stop()
    this.#speaker.close?.()
    this.#at = undefined
    void this.#source.show(undefined)
    this.#set({ status: 'off', timer: undefined, error })
  }

  setSpeed(speed: number) {
    this.#kept.speed = speed
    this.#save()
    this.#set({ speed })
    if (this.state.status === 'playing') this.#resume()
  }

  setVoice(id: string) {
    this.#kept.voices[tongue(this.#source.language)] = id
    this.#save()
    this.#set({ voice: id })
    if (this.state.status === 'playing') this.#resume()
  }

  /** Pauses after this many minutes, or at the end of the chapter. */
  setTimer(timer: SleepTimer) {
    clearTimeout(this.#clock)
    this.#set({ timer })
    if (typeof timer === 'number') this.#clock = setTimeout(() => {
      this.#set({ timer: undefined })
      this.pause()
    }, timer * 60_000)
  }

  #save() {
    try { localStorage.setItem(key, JSON.stringify(this.#kept)) } catch { /* this visit only */ }
  }
}
