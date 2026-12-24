import { useEffect, useRef, useState, type ReactNode } from 'react'
import { api } from '../api'
import { useUnsavedSettings } from '../deviceSetting'
import buttons from '../pages/pages.module.css'
import styles from './desktopProfile.module.css'

type Issue = { kind: 'newer'; version: number } |
  { kind: 'unreadable'; backup: boolean; detail: string } |
  { kind: 'restored' }
export type StartupNotice = 'unclean' | 'rendererStopped' | 'guardUnavailable'
type ProfileStatus = { recovery: Record<string, Issue>; writes: Record<string, string>; startup: StartupNotice | null }
const statusPath = '/api/local/profile'

/** No reader or sync UI mounts until we've checked that the desktop profile is usable. */
export function DesktopProfile({ children }: { children: (startup: StartupNotice | null) => ReactNode }) {
  const [status, setStatus] = useState<ProfileStatus>()
  const [failed, setFailed] = useState(false)
  const unsaved = useUnsavedSettings()

  useEffect(() => {
    let request: AbortController | undefined
    const load = () => {
      request?.abort()
      const current = new AbortController()
      request = current
      void api<ProfileStatus>('GET', statusPath, undefined, { signal: current.signal }).then((result) => {
        if (!current.signal.aborted) {
          setStatus(result)
          setFailed(false)
        }
      }).catch(() => {
        if (!current.signal.aborted) setFailed(true)
      })
    }
    load()
    const timer = window.setInterval(load, 1500)
    window.addEventListener('focus', load)
    window.addEventListener('monterrey:profile-check', load)
    return () => {
      request?.abort()
      window.clearInterval(timer)
      window.removeEventListener('focus', load)
      window.removeEventListener('monterrey:profile-check', load)
    }
  }, [])

  if (!status) return <main className={styles.screen}>
    <p role="status">{failed ? 'Could not check the desktop profile. Retrying…' : 'Checking the desktop profile…'}</p>
  </main>
  if (Object.keys(status.recovery).length > 0) return <Recovery issues={status.recovery} />

  const writes = Object.entries(status.writes)
  return <>
    {children(status.startup)}
    <aside className={styles.notice} role="alert" hidden={writes.length === 0 && !unsaved}>
      <strong>Monterrey couldn’t finish saving.</strong>
      <ul>{writes.map(([file, detail]) => <li key={file}>{detail}</li>)}
        {unsaved && <li>A setting you changed couldn’t be saved. It lasts until you close this window.</li>}</ul>
      <p>Check free disk space and app data folder permissions, then repeat the change.</p>
    </aside>
  </>
}

export function DesktopStartupNotice({ reason }: { reason: StartupNotice }) {
  const message = {
    unclean: 'Monterrey did not close cleanly last time. It opened the library instead of reopening your windows or startup files.',
    rendererStopped: 'The reading window stopped unexpectedly. Monterrey opened the library to avoid reopening the same page.',
    guardUnavailable: 'Monterrey could not save its startup check. It won’t automatically restore your previous windows.',
  }[reason]
  return <p className={styles.startup} role="status">{message}</p>
}

function Recovery({ issues }: { issues: ProfileStatus['recovery'] }) {
  const [busy, setBusy] = useState<string>()
  const [error, setError] = useState('')
  const heading = useRef<HTMLHeadingElement>(null)
  const entries = Object.entries(issues)
  const restored = entries.every(([, issue]) => issue.kind === 'restored')

  useEffect(() => heading.current?.focus(), [])

  async function restore(file: string) {
    setBusy(file)
    setError('')
    try {
      await api('POST', `${statusPath}/restore`, file)
    } catch (e) {
      setError((e as Error).message)
    } finally {
      setBusy(undefined)
      dispatchEvent(new Event('monterrey:profile-check'))
    }
  }

  return <main className={styles.screen} aria-labelledby="profile-heading">
    <section className={styles.card}>
      <h1 ref={heading} tabIndex={-1} id="profile-heading">{restored ? 'Backup restored' : 'Monterrey needs to check your profile'}</h1>
      <p>{restored ? 'Quit and reopen Monterrey to load your restored data.' :
        'Monterrey won’t open the library or save changes while these files need attention.'}</p>
      <ul className={styles.files}>
        {entries.map(([file, issue]) => <li key={file}>
          <h2>{file}</h2>
          {issue.kind === 'newer' && <p>This file uses a newer profile format (version {issue.version}).
            Open it with the same or a newer version of Monterrey. The file was not changed.</p>}
          {issue.kind === 'restored' && <p>The previous saved version was restored.</p>}
          {issue.kind === 'unreadable' && <>
            <p>{issue.backup ? 'This file could not be opened. You can restore the previous saved version.' :
              'This file could not be opened and there is no readable backup. Quit before replacing the file with a copy of your own.'}</p>
            <p className={styles.detail}>{issue.detail}</p>
            {issue.backup && <button type="button" className={buttons.primaryButton} disabled={Boolean(busy)}
              onClick={() => { void restore(file) }}>{busy === file ? 'Restoring…' : `Restore backup of ${file}`}</button>}
          </>}
        </li>)}
      </ul>
      {error && <p className={buttons.error} role="alert">{error}</p>}
      <button type="button" className={buttons.secondaryButton} disabled={Boolean(busy)} onClick={() => {
        void api('POST', `${statusPath}/quit`).catch((e: Error) => setError(e.message))
      }}>Quit Monterrey</button>
    </section>
  </main>
}
