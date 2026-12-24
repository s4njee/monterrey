import { useEffect, useState } from 'react'
import { api } from '../api'
import pages from '../pages/pages.module.css'
import styles from './desktopSettings.module.css'
import { NewerRelease } from './NewerRelease'

type Updates = {
  version: string
  /** Whether the reader asked for a daily check. */
  check: boolean
  checkedAt: number
  error: string
  newer: { version: string; page: string; notes: string } | null
  /** The notice about the newer version was closed. */
  dismissed: boolean
}
const endpoint = '/api/local/updates'

/** Whether to look for a newer release each day, off to begin with, or only now (B1.7). */
export function UpdateChoice() {
  const [updates, setUpdates] = useState<Updates>()
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  useEffect(() => {
    api<Updates>('GET', endpoint).then((u) => setUpdates((now) => now ?? u)).catch((e: Error) => setError(e.message))
  }, [])

  async function run(work: () => Promise<Updates>) {
    setBusy(true)
    setError('')
    try { setUpdates(await work()) }
    catch (e) { setError((e as Error).message) }
    finally { setBusy(false) }
  }

  const problem = error || updates?.error
  return <fieldset className={styles.zoom}>
    <legend>Updates</legend>
    <label className={pages.checkRow}>
      <input type="checkbox" data-setting="updates" checked={updates?.check ?? false} disabled={!updates || busy}
        onChange={(e) => { const check = e.target.checked; void run(() => api('PUT', endpoint, { check })) }} />
      Check for new releases once a day
    </label>
    <p className="t-caption">GitHub sees this computer’s address, and nothing about your library. Nothing is downloaded or installed.</p>
    <button type="button" className={styles.button} disabled={!updates || busy}
      onClick={() => void run(() => api('POST', `${endpoint}/now`))}>{busy ? 'Checking…' : 'Check now'}</button>
    {updates?.newer ? <NewerRelease of="app" newer={updates.newer} version={updates.version} />
      : <p role="status">{updates && `This app is ${updates.version}.${updates.checkedAt
        ? ` No newer release on ${new Date(updates.checkedAt).toLocaleDateString()}.` : ''}`}</p>}
    {problem && <p role="alert">{problem}</p>}
  </fieldset>
}

/** Says once in the library that there's a newer release, for a reader who asked to be told. */
export function UpdateNotice() {
  const [updates, setUpdates] = useState<Updates>()
  useEffect(() => { api<Updates>('GET', endpoint).then(setUpdates).catch(() => {}) }, [])
  if (!updates?.check || !updates.newer || updates.dismissed) return null
  const { newer, version } = updates
  return <NewerRelease of="app" newer={newer} version={version}>{' · '}
    <button type="button" className={pages.linkButton} onClick={() => {
      setUpdates(undefined)
      void api('PUT', endpoint, { dismiss: newer.version }).catch(() => {})
    }}>Not now</button>
  </NewerRelease>
}
