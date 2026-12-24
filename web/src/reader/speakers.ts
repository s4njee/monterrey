// What says the words of a book read aloud (B15.5, B15.6): the browser's voices, the Linux desktop's
// (WebKitGTK gives pages none, so the app asks the system's speech service), or the book's recording.
import { api } from '../api'
import { desktop } from '../platform'
import type { Said, SpeakOptions, Speaker, Spoke } from './readAloud'
import type { Voice } from './readAloudRules'

const cannot = 'This device could not read aloud. Check its speech settings and sound.'

class BrowserSpeaker implements Speaker {
  #found: SpeechSynthesisVoice[] = []
  // Kept, or Chrome can throw the utterance away before it has said when it ends.
  #saying: { utterance: SpeechSynthesisUtterance; end: (spoke: Spoke) => void } | undefined

  async voices(): Promise<Voice[]> {
    const read = () => { this.#found = speechSynthesis.getVoices() }
    read()
    // They can arrive a moment after they're first asked for.
    if (!this.#found.length) await new Promise<void>((resolve) => {
      const done = () => { clearTimeout(wait); speechSynthesis.removeEventListener('voiceschanged', done); resolve() }
      const wait = setTimeout(done, 2000)
      speechSynthesis.addEventListener('voiceschanged', done)
    })
    read()
    return this.#found.map((voice) => ({
      id: voice.voiceURI, name: voice.name, language: voice.lang, network: !voice.localService,
    }))
  }

  speak(said: Said, { voice, speed, language, reached }: SpeakOptions) {
    return new Promise<Spoke>((resolve, reject) => {
      const utterance = new SpeechSynthesisUtterance(said.text)
      const own = this.#found.find((one) => one.voiceURI === voice?.id)
      if (own) utterance.voice = own
      utterance.lang = own?.lang ?? language ?? ''
      utterance.rate = speed
      let silent: ReturnType<typeof setTimeout> | undefined
      const settle = () => {
        clearTimeout(silent)
        if (this.#saying?.utterance === utterance) this.#saying = undefined
      }
      const end = (spoke: Spoke) => { settle(); resolve(spoke) }
      const fail = () => { settle(); reject(new Error(cannot)) }
      utterance.onstart = () => clearTimeout(silent)
      utterance.onend = () => end('done')
      utterance.onerror = (event) => event.error === 'canceled' || event.error === 'interrupted' ? end('stopped') : fail()
      utterance.onboundary = (event) => reached(event.charIndex / said.text.length)
      silent = setTimeout(() => { speechSynthesis.cancel(); fail() }, 8000)
      this.#saying = { utterance, end }
      speechSynthesis.speak(utterance)
    })
  }

  stop() {
    this.#saying?.end('stopped')
    speechSynthesis.cancel()
  }
}

class SystemSpeaker implements Speaker {
  #talking = false

  async voices() {
    return (await api<{ voices: Voice[] }>('GET', '/api/local/speech')).voices
  }

  async speak(said: Said, { voice, speed, language, reached }: SpeakOptions): Promise<Spoke> {
    this.#talking = true
    // It doesn't say how far it is: about 15 letters a second, for turning a page in mid-sentence.
    const began = Date.now()
    const clock = setInterval(() => {
      reached(Math.min(0.97, (Date.now() - began) / 1000 * 15 * speed / said.text.length))
    }, 250)
    try {
      // Answers when it has been said, or stopped.
      const { done } = await api<{ done: boolean }>('POST', '/api/local/speech', {
        text: said.text, voice: voice?.id, language: voice?.language ?? language, speed,
      })
      return done ? 'done' : 'stopped'
    } finally {
      clearInterval(clock)
      this.#talking = false
    }
  }

  stop() {
    if (this.#talking) void api('DELETE', '/api/local/speech').catch(() => {})
  }
}

/** Plays the narration that came with the book, on from one sentence to the next without a break. */
export class ClipSpeaker implements Speaker {
  #audio = new Audio()
  #end: ((spoke: Spoke) => void) | undefined

  voices() { return Promise.resolve([]) }

  speak(said: Said, { speed, reached }: SpeakOptions) {
    const clip = said.clip!, audio = this.#audio
    this.#end = undefined
    return new Promise<Spoke>((resolve, reject) => {
      let frame: ReturnType<typeof setInterval> | undefined
      const settle = () => {
        clearInterval(frame)
        audio.onended = audio.onerror = null
        this.#end = undefined
      }
      const end = (spoke: Spoke) => { settle(); resolve(spoke) }
      const fail = () => { settle(); audio.pause(); reject(new Error('The book’s recording could not be played.')) }
      this.#end = end
      audio.onended = () => end('done')
      audio.onerror = fail
      const src = new URL(clip.src, location.href).href
      if (audio.src !== src) audio.src = src
      // The next sentence usually follows on: no jump then, which would be heard.
      if (audio.paused || Math.abs(audio.currentTime - clip.begin) > 0.35) audio.currentTime = clip.begin
      audio.playbackRate = speed
      audio.play().catch((error: Error) => { if (error.name !== 'AbortError') fail() })
      frame = setInterval(() => {
        const length = Math.min(clip.end, audio.duration || Infinity) - clip.begin
        if (audio.seeking || audio.currentTime < clip.begin - 0.35) return
        if (audio.currentTime >= clip.end - 0.02) end('done')
        else if (Number.isFinite(length) && length > 0) reached(Math.max(0, audio.currentTime - clip.begin) / length)
      }, 40)
    })
  }

  stop() {
    this.#audio.pause()
    this.#end?.('stopped')
  }
}

export const canSpeak = 'speechSynthesis' in window || desktop

/** The device's voices. */
export function deviceSpeaker(): Speaker {
  return 'speechSynthesis' in window ? new BrowserSpeaker() : new SystemSpeaker()
}
