// The page theme by time of day (backlog B3.8): a day look and a night look,
// switched at set local times or at sunrise and sunset for a place the reader
// picked. Never the device's location. Mirrors app/lib/data/page_schedule.dart;
// both are checked against design/reading-settings.json's sunCases.

export type Place = { name: string; lat: number; lon: number }

/** Sunrise or sunset on a place's local date, or whether the sun stays up or down all day. */
export type SunEvent = Date | 'up' | 'down'

const rad = (deg: number) => deg * Math.PI / 180
const deg = (r: number) => r * 180 / Math.PI
const mod = (n: number, m: number) => ((n % m) + m) % m

/**
 * Sunrise or sunset for [lat, lon] on the local calendar day [year, month (1–12), day],
 * by the Almanac for Computers (1990) method: within a minute or two away from the poles.
 */
export function sunEvent(lat: number, lon: number, year: number, month: number, day: number, rising: boolean): SunEvent {
  const midnight = Date.UTC(year, month - 1, day)
  const n = Math.round((midnight - Date.UTC(year, 0, 1)) / 86_400_000) + 1
  const lngHour = lon / 15
  const local = rising ? 6 : 18
  const t = n + (local - lngHour) / 24
  const m = 0.9856 * t - 3.289
  const l = mod(m + 1.916 * Math.sin(rad(m)) + 0.020 * Math.sin(rad(2 * m)) + 282.634, 360)
  let ra = mod(deg(Math.atan(0.91764 * Math.tan(rad(l)))), 360)
  ra = (ra + Math.floor(l / 90) * 90 - Math.floor(ra / 90) * 90) / 15
  const sinDec = 0.39782 * Math.sin(rad(l))
  const cosDec = Math.cos(Math.asin(sinDec))
  const cosH = (Math.cos(rad(90.833)) - sinDec * Math.sin(rad(lat))) / (cosDec * Math.cos(rad(lat)))
  if (cosH > 1) return 'down'
  if (cosH < -1) return 'up'
  const h = (rising ? 360 - deg(Math.acos(cosH)) : deg(Math.acos(cosH))) / 15
  let ut = mod(h + ra - 0.06571 * t - 6.622 - lngHour, 24)
  // Back onto the place's own day: a sunrise in Sydney is the evening before in UTC.
  ut += 24 * Math.round((local - lngHour - ut) / 24)
  return new Date(midnight + ut * 3_600_000)
}

/** Sunrises and sunsets around [now], oldest first, with whether each starts the day. */
function sunChanges(place: Place, now: Date): { at: Date; day: boolean }[] | boolean {
  const changes: { at: Date; day: boolean }[] = []
  let allDay: boolean | undefined
  for (const offset of [-1, 0, 1]) {
    const date = new Date(now.getTime() + offset * 86_400_000)
    const [y, m, d] = [date.getUTCFullYear(), date.getUTCMonth() + 1, date.getUTCDate()]
    for (const rising of [true, false]) {
      const event = sunEvent(place.lat, place.lon, y, m, d, rising)
      if (event instanceof Date) changes.push({ at: event, day: rising })
      else if (offset === 0) allDay = event === 'up'
    }
  }
  if (!changes.length && allDay !== undefined) return allDay
  return changes.sort((a, b) => a.at.getTime() - b.at.getTime())
}

const minutes = (clock: string) => {
  const [h, m] = clock.split(':').map(Number)
  return h * 60 + m
}

/** Whether it's the schedule's night at [now]. */
export function isNight(schedule: { mode: 'times' | 'sunset'; dayAt: string; nightAt: string; place?: Place }, now: Date): boolean {
  if (schedule.mode === 'sunset' && schedule.place) {
    const changes = sunChanges(schedule.place, now)
    if (typeof changes === 'boolean') return !changes
    const last = changes.filter((c) => c.at <= now).pop()
    // Polar summer or winter edges: before the first change, the opposite of it.
    return last ? !last.day : changes[0].day
  }
  const at = now.getHours() * 60 + now.getMinutes()
  const day = minutes(schedule.dayAt), night = minutes(schedule.nightAt)
  if (day === night) return false
  return day < night ? at < day || at >= night : at >= night && at < day
}

/** When the schedule next switches after [now], if it does within a day. */
export function nextChange(schedule: { mode: 'times' | 'sunset'; dayAt: string; nightAt: string; place?: Place }, now: Date): Date | undefined {
  if (schedule.mode === 'sunset' && schedule.place) {
    const changes = sunChanges(schedule.place, now)
    return typeof changes === 'boolean' ? undefined : changes.find((c) => c.at > now)?.at
  }
  const clock = isNight(schedule, now) ? schedule.dayAt : schedule.nightAt
  if (schedule.dayAt === schedule.nightAt) return undefined
  const next = new Date(now)
  next.setHours(0, minutes(clock), 0, 0)
  if (next <= now) next.setDate(next.getDate() + 1)
  return next
}

/** A local time as the reader's clock shows it, e.g. 21:04 or 9:04 PM. */
export const clockLabel = (at: Date) => at.toLocaleTimeString(undefined, { hour: 'numeric', minute: '2-digit' })
