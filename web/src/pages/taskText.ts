// How Admin words the server's tasks, their times and its log (B14.1).
import type { LogLine, ServerTask } from '../api'

/** "every day", "every 6 hours": an interval in seconds. */
export function every(seconds: number) {
  if (seconds % 86400 === 0) return seconds === 86400 ? 'every day' : `every ${seconds / 86400} days`
  if (seconds % 3600 === 0) return seconds === 3600 ? 'every hour' : `every ${seconds / 3600} hours`
  return `every ${Math.round(seconds / 60)} minutes`
}

const usualIntervals = [-1, 0, 900, 3600, 6 * 3600, 86400, 7 * 86400]

/** The intervals to choose from, with the one a library has if it was set some other way. */
export function scanIntervals(current: number) {
  return usualIntervals.includes(current) ? usualIntervals : [...usualIntervals, current].sort((x, y) => x - y)
}

export function scanIntervalLabel(seconds: number) {
  if (seconds < 0) return 'As often as the server’s setting'
  if (seconds === 0) return 'Not on a schedule'
  const words = every(seconds)
  return words[0].toUpperCase() + words.slice(1)
}

/** What a task is called, and what it does. */
export function taskName(t: ServerTask) {
  switch (t.kind) {
    case 'scan': return { name: `Scan ${t.library}`, does: 'Finds new, changed and removed files.' }
    case 'backup': return { name: 'Back up the database', does: 'Copies accounts, reading history and settings. Books aren’t included.' }
    case 'copy': return { name: 'Copy the backup off this machine', does: 'Runs the server’s MONTERREY_BACKUP_COMMAND for the newest backup.' }
    case 'covers': return { name: 'Rebuild covers', does: 'Makes every cover again from its file, except those you chose. Can take hours in a big library.' }
    case 'search': return { name: 'Rebuild the search index', does: 'Use it if searches miss books. Saving waits until it’s done.' }
    case 'cache': return { name: 'Clean up the page cache', does: 'Clears the comics read longest ago once the cache is over its limit.' }
    case 'updates': return { name: 'Check for a newer release', does: 'Asks GitHub, which sees this server’s address and nothing about your library.' }
  }
}

/** "0.4 s", "12 s", "3 min 5 s", "2 h 10 min". */
export function took(ms: number) {
  if (ms < 10_000) return `${(ms / 1000).toFixed(1)} s`
  const seconds = Math.round(ms / 1000)
  if (seconds < 60) return `${seconds} s`
  const minutes = Math.floor(seconds / 60)
  if (minutes < 60) return seconds % 60 ? `${minutes} min ${seconds % 60} s` : `${minutes} min`
  return minutes % 60 ? `${Math.floor(minutes / 60)} h ${minutes % 60} min` : `${minutes / 60} h`
}

/** When a task runs next by itself. */
export function nextRun(t: ServerTask, now: number) {
  if (t.kind === 'copy') return 'After each backup'
  if (!t.next) return t.watch ? 'When files change' : 'When you start it'
  const when = t.next * 1000 <= now ? 'Soon' : new Date(t.next * 1000).toLocaleString()
  return t.watch ? `${when}, or when files change` : when
}

/** The log's durations are in nanoseconds. */
const duration = (ns: number) => (ns < 1e9 ? `${Math.round(ns / 1e5) / 10} ms` : took(ns / 1e6))

/** A log line's own fields, as key=value. */
export function logFields(line: LogLine) {
  return Object.entries(line).filter(([key, value]) => !['time', 'level', 'msg'].includes(key) && value !== null && value !== '')
    .map(([key, value]) => `${key}=${(key === 'dur' || key === 'took') && typeof value === 'number' ? duration(value) : typeof value === 'object' ? JSON.stringify(value) : String(value)}`).join(' ')
}

export type LogLevel = 'all' | 'problems'

/** The lines to show, newest first: all, or warnings and errors, that hold every word typed. */
export function filterLog(lines: LogLine[], level: LogLevel, text: string) {
  const words = text.toLowerCase().split(/\s+/).filter(Boolean)
  return lines.filter((line) => {
    if (level === 'problems' && line.level !== 'WARN' && line.level !== 'ERROR') return false
    if (!words.length) return true
    const all = `${line.msg ?? ''} ${logFields(line)}`.toLowerCase()
    return words.every((word) => all.includes(word))
  }).reverse()
}
