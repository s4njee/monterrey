// Page colours of the reader's own and the page theme by time of day (backlog
// B3.8), in their own window opened from the reading settings, so the panel
// stays short. Both sync with the other settings.
import { useId, useState } from 'react'
import { contrast } from '../colors'
import { clockLabel, isNight, nextChange } from './pageSchedule'
import { ReaderDialog } from './ReaderDialog'
import { kelvin, lowContrast, pageThemes, useScheduleClock, type PageColors, type ReadingSettings, type ScheduledLook, type ThemeSchedule } from './readingSettings'
import { pageColorDefaults, places, scheduleDefaults } from './readingDefaults'
import styles from './reader.module.css'

/** The page and text colour pickers, with a warning when they're hard to tell apart. */
export function CustomColors({ colors, change }: { colors?: PageColors; change: (colors: PageColors) => void }) {
  const current = colors ?? { bg: pageColorDefaults.bg, ink: pageColorDefaults.ink }
  const ratio = contrast(current.ink, current.bg)
  const note = useId()
  return <fieldset className={styles.pageColors} aria-describedby={note}>
    <legend className={styles.rowLabel}>Custom colours</legend>
    <label>Page <input type="color" data-setting="custom-bg" value={current.bg.toLowerCase()}
      onChange={(e) => change({ ...current, bg: e.target.value.toUpperCase() })} /></label>
    <label>Text <input type="color" data-setting="custom-ink" value={current.ink.toLowerCase()}
      onChange={(e) => change({ ...current, ink: e.target.value.toUpperCase() })} /></label>
    <p id={note} className="t-caption" role="status" data-warning={lowContrast(current) || undefined}>
      {lowContrast(current)
        ? `Contrast ${ratio.toFixed(1)}:1: text may be hard to read. ${pageColorDefaults.minContrast}:1 or more is easier.`
        : `Contrast ${ratio.toFixed(1)}:1.`}
    </p>
  </fieldset>
}

const looks = pageThemes.filter((t) => t.id !== 'auto')
const other = 'other'

function LookRow({ label, look, change }: { label: string; look: ScheduledLook; change: (look: ScheduledLook) => void }) {
  return <div className={styles.scheduleLook} role="group" aria-label={label}>
    <label>{label}
      <select data-setting={`schedule-${label.toLowerCase()}`} value={look.pageTheme}
        onChange={(e) => change({ ...look, pageTheme: e.target.value as ScheduledLook['pageTheme'] })}>
        {looks.map((t) => <option key={t.id} value={t.id}>{t.label}</option>)}
      </select>
    </label>
    <label>Warmth <span>{look.warmth === 0 ? 'Off' : `${kelvin(look.warmth)}K`}</span>
      <input type="range" min={0} max={1} step={0.05} value={look.warmth}
        aria-valuetext={look.warmth === 0 ? 'Off' : `${kelvin(look.warmth)} Kelvin`}
        onChange={(e) => change({ ...look, warmth: Number(e.target.value) })} />
    </label>
  </div>
}

/** Whether a place is one of the listed ones. */
const listed = (name: string | undefined) => places.some((p) => p.name === name)

/**
 * Switches the page colour and warmth between a day and a night look, at set
 * times or at sunrise and sunset for a place picked from the list or typed in.
 * The device's location is never asked for.
 */
export function ScheduleControls({ schedule, change }: {
  schedule?: ThemeSchedule
  change: (schedule: ThemeSchedule | undefined) => void
}) {
  const [typing, setTyping] = useState(() => !!schedule?.place && !listed(schedule.place.name))
  const now = useScheduleClock(schedule)
  const on = (): ThemeSchedule => ({
    mode: 'times', dayAt: scheduleDefaults.dayAt, nightAt: scheduleDefaults.nightAt,
    day: { ...scheduleDefaults.day }, night: { ...scheduleDefaults.night },
  })
  const night = schedule && isNight(schedule, now)
  const next = schedule && nextChange(schedule, now)
  return <fieldset className={styles.schedule}>
    <legend className="visually-hidden">Schedule</legend>
    <label className={styles.check}>
      <input type="checkbox" data-setting="schedule" checked={!!schedule} onChange={(e) => change(e.target.checked ? on() : undefined)} />
      Change by time of day
    </label>
    {schedule && <>
      <div className={styles.segmented} role="radiogroup" aria-label="Switch at">
        {(['times', 'sunset'] as const).map((mode) => <button key={mode} type="button" role="radio" aria-checked={schedule.mode === mode}
          onClick={() => change({ ...schedule, mode, place: schedule.place ?? (mode === 'sunset' ? { ...places.find((p) => p.name === 'London')! } : undefined) })}>
          {mode === 'times' ? 'Set times' : 'Sunrise and sunset'}
        </button>)}
      </div>
      {schedule.mode === 'times' ? <div className={styles.scheduleTimes}>
        <label>Day from <input type="time" data-setting="day-at" value={schedule.dayAt} required
          onChange={(e) => e.target.value && change({ ...schedule, dayAt: e.target.value })} /></label>
        <label>Night from <input type="time" data-setting="night-at" value={schedule.nightAt} required
          onChange={(e) => e.target.value && change({ ...schedule, nightAt: e.target.value })} /></label>
      </div> : <div className={styles.scheduleTimes}>
        <label>Place <select data-setting="place" value={typing ? other : schedule.place?.name}
          onChange={(e) => {
            if (e.target.value === other) { setTyping(true); return }
            setTyping(false)
            const place = places.find((p) => p.name === e.target.value)
            if (place) change({ ...schedule, place: { ...place } })
          }}>
          {places.map((p) => <option key={p.name} value={p.name}>{p.name}</option>)}
          <option value={other}>Somewhere else…</option>
        </select></label>
        {typing && <Coordinates place={schedule.place} change={(place) => change({ ...schedule, place })} />}
        <p className="t-caption">Sunrise and sunset are worked out for this place. Your location is never used.</p>
      </div>}
      <LookRow label="Day" look={schedule.day} change={(day) => change({ ...schedule, day })} />
      <LookRow label="Night" look={schedule.night} change={(night) => change({ ...schedule, night })} />
      <p className="t-caption" role="status" data-schedule-now={night ? 'night' : 'day'}>
        {night ? 'Night' : 'Day'} now{next ? ` · ${night ? 'day' : 'night'} from ${clockLabel(next)}` : ''}
      </p>
    </>}
  </fieldset>
}

function Coordinates({ place, change }: { place?: ThemeSchedule['place']; change: (place: NonNullable<ThemeSchedule['place']>) => void }) {
  const [lat, setLat] = useState(String(place?.lat ?? ''))
  const [lon, setLon] = useState(String(place?.lon ?? ''))
  function commit(nextLat: string, nextLon: string) {
    const la = Number(nextLat), lo = Number(nextLon)
    if (nextLat.trim() && nextLon.trim() && Math.abs(la) <= 90 && Math.abs(lo) <= 180) {
      change({ name: `${la.toFixed(2)}, ${lo.toFixed(2)}`, lat: la, lon: lo })
    }
  }
  return <div className={styles.scheduleTimes}>
    <label>Latitude <input type="number" data-setting="lat" min={-90} max={90} step="0.01" value={lat}
      onChange={(e) => { setLat(e.target.value); commit(e.target.value, lon) }} /></label>
    <label>Longitude <input type="number" data-setting="lon" min={-180} max={180} step="0.01" value={lon}
      onChange={(e) => { setLon(e.target.value); commit(lat, e.target.value) }} /></label>
  </div>
}

/**
 * The Page colours window: docked at the bottom over a clear backdrop, so the
 * page behind shows each change. Editing the colours picks Custom, unless a
 * schedule is choosing the colours.
 */
export function PageColorsWindow({ settings: s, scheduled, update, close }: {
  settings: ReadingSettings
  /** Whether a schedule is choosing the colours. */
  scheduled: boolean
  update: (change: Partial<ReadingSettings>) => void
  close: () => void
}) {
  return <ReaderDialog title="Page colours" close={close} preview initialFocus="[data-setting=custom-bg]">
    <div className={styles.pageColorsWindow}>
      <CustomColors colors={s.pageColors}
        change={(pageColors) => update(scheduled ? { pageColors } : { pageColors, pageTheme: 'custom' })} />
      <ScheduleControls schedule={s.themeSchedule} change={(themeSchedule) => update({ themeSchedule })} />
    </div>
  </ReaderDialog>
}
