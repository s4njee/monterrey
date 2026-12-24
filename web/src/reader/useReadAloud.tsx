// Read aloud's button and bar in the reader (backlog B15.5), the same for EPUBs and PDFs.
import { useEffect, useMemo, useRef, useState, type ReactNode } from 'react'
import { ReadAloud, type AloudSource, type AloudState, type Said, type SleepTimer } from './readAloud'
import { speeds, timers } from './readAloudRules'
import { canSpeak, ClipSpeaker, deviceSpeaker } from './speakers'
import styles from './reader.module.css'

export type ReaderAloud = { on: boolean; toggle: () => void; bar: ReactNode }

/**
 * `make` answers with the book's sentences when reading starts; without it there's nothing to read.
 * Everything stops when the reader closes.
 */
export function useReadAloud(make: (() => Promise<AloudSource<Said>>) | undefined): ReaderAloud | undefined {
  const [state, setState] = useState<AloudState>()
  const reading = useRef<ReadAloud<Said> | undefined>(undefined)
  useEffect(() => () => {
    reading.current?.stop()
    reading.current = undefined
  }, [])
  const wake = useMemo(() => new ScreenAwake(), [])
  const playing = state?.status === 'playing'
  useEffect(() => {
    wake.set(playing)
    return () => wake.set(false)
  }, [wake, playing])
  if (!make || !canSpeak) return undefined
  const on = !!state && state.status !== 'off'

  async function start() {
    const source = await make!()
    const speaker = source.narrated ? new ClipSpeaker() : deviceSpeaker()
    const next = new ReadAloud(source, speaker, () => { if (reading.current === next) setState(next.state) })
    reading.current?.stop()
    reading.current = next
    setState(next.state)
    void next.start()
  }

  return {
    on,
    toggle: () => { if (on) reading.current?.toggle(); else void start() },
    bar: on || state?.error ? <AloudBar state={state!} reading={reading} dismiss={() => setState(undefined)} /> : undefined,
  }
}

/** Keeps the screen on while it reads, where the browser can: a browser stops talking behind a locked screen. */
class ScreenAwake {
  #wanted = false
  #lock: WakeLockSentinel | undefined

  constructor() {
    document.addEventListener('visibilitychange', () => { if (!document.hidden) void this.#take() })
  }

  set(wanted: boolean) {
    this.#wanted = wanted
    if (wanted) void this.#take()
    else {
      void this.#lock?.release().catch(() => {})
      this.#lock = undefined
    }
  }

  async #take() {
    if (!this.#wanted || !('wakeLock' in navigator)) return
    try {
      const lock = await navigator.wakeLock.request('screen')
      if (this.#wanted) this.#lock = lock
      else await lock.release()
    } catch { /* a low battery refuses it */ }
  }
}

const Icon = ({ path }: { path: string }) => <svg width="16" height="16" viewBox="0 0 16 16" aria-hidden="true">
  <path d={path} fill="currentColor" />
</svg>

export const SpeakerIcon = () => <svg width="16" height="16" viewBox="0 0 16 16" aria-hidden="true" style={{ display: 'block' }}>
  <path d="M2 6h2.6L8 3v10L4.6 10H2z" fill="currentColor" />
  <path d="M10.4 5.6a3.4 3.4 0 0 1 0 4.8M12.2 3.6a6.2 6.2 0 0 1 0 8.8" fill="none" stroke="currentColor" strokeWidth="1.4" strokeLinecap="round" />
</svg>

function AloudBar({ state, reading, dismiss }: {
  state: AloudState; reading: { current: ReadAloud<Said> | undefined }; dismiss: () => void
}) {
  if (state.status === 'off') return <div className={styles.aloud} role="alert">
    <span>{state.error}</span>
    <button type="button" className={styles.control} onClick={dismiss}>Close</button>
  </div>
  const playing = state.status === 'playing'
  const names = new Intl.DisplayNames(undefined, { type: 'language' })
  const language = (tag: string) => {
    try { return names.of(tag.replace('_', '-')) ?? tag } catch { return tag }
  }
  // Voices of one name are told apart by their language.
  const name = ({ name: own, language: tag }: AloudState['voices'][number]) =>
    own.toLowerCase().includes(language(tag).toLowerCase()) ? own : `${own} · ${language(tag)}`
  return <div className={styles.aloud} role="group" aria-label="Read aloud">
    <span className={styles.aloudButtons}>
      <button type="button" className={styles.control} aria-label="Previous sentence"
        onClick={() => { void reading.current?.step(-1) }}><Icon path="M3 3h2v10H3zM13 3v10L6 8z" /></button>
      <button type="button" className={styles.control} aria-label={playing ? 'Pause reading' : 'Go on reading'}
        onClick={() => reading.current?.toggle()}><Icon path={playing ? 'M4 3h3v10H4zM9 3h3v10H9z' : 'M4 2.5v11l9-5.5z'} /></button>
      <button type="button" className={styles.control} aria-label="Next sentence"
        onClick={() => { void reading.current?.step(1) }}><Icon path="M11 3h2v10h-2zM3 3l7 5-7 5z" /></button>
    </span>
    <label>Speed
      <select data-setting="aloud-speed" value={state.speed} onChange={(event) => reading.current?.setSpeed(Number(event.target.value))}>
        {speeds.map((speed) => <option key={speed} value={speed}>{speed}×</option>)}
      </select>
    </label>
    {!state.narrated && <label>Voice
      <select data-setting="aloud-voice" value={state.voice} disabled={!state.voices.length}
        onChange={(event) => reading.current?.setVoice(event.target.value)}>
        {state.voices.map((voice) => <option key={voice.id} value={voice.id}>{name(voice)}</option>)}
      </select>
    </label>}
    <label>Sleep timer
      <select data-setting="aloud-timer" value={state.timer ?? ''} onChange={(event) => {
        const value = event.target.value
        reading.current?.setTimer((value === 'chapter' ? value : Number(value) || undefined) as SleepTimer)
      }}>
        <option value="">Off</option>
        {timers.map((minutes) => <option key={minutes} value={minutes}>{minutes} minutes</option>)}
        <option value="chapter">End of chapter</option>
      </select>
    </label>
    <button type="button" className={styles.control} onClick={() => reading.current?.stop()}>Stop</button>
  </div>
}
