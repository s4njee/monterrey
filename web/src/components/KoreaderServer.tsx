import { useEffect, useState, type FormEvent } from 'react'
import { api } from '../api'
import styles from './desktopSettings.module.css'

type Account = { url: string; user: string; address: string; passwordUntilQuit: boolean }
const endpoint = '/api/local/koreader'

/** Monterrey Desktop's KOReader sync server, for the books on this computer (B12.2). */
export function KoreaderServer() {
  const [account, setAccount] = useState<Account | null>()
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  const [draft, setDraft] = useState({ url: '', user: '', password: '', create: false })

  async function run(act: () => Promise<{ account: Account | null }>) {
    setBusy(true)
    setError('')
    try {
      setAccount((await act()).account)
      setDraft({ url: '', user: '', password: '', create: false })
    } catch (e) { setError((e as Error).message) } finally { setBusy(false) }
  }
  useEffect(() => {
    api<{ account: Account | null }>('GET', endpoint).then((r) => setAccount(r.account)).catch((e: Error) => setError(e.message))
  }, [])

  function signIn(event: FormEvent) {
    event.preventDefault()
    void run(() => api('PUT', endpoint, draft))
  }

  return <details className={styles.details}>
    <summary data-setting="koreader">KOReader sync</summary>
    <p>Pick up where an e-reader with KOReader left a book on this computer, and send your place there. Both need the
      same file. Books from your Cafe server use that server’s own KOReader address, under Account on its web page.</p>
    {account && <>
      <p>Signed in to {account.address} as {account.user}. A book’s page shows the place your e-reader sent.</p>
      {account.passwordUntilQuit && <p>The password couldn’t be saved in the keychain, so it lasts until you quit.</p>}
      <button type="button" className={styles.button} disabled={busy}
        onClick={() => void run(() => api('DELETE', endpoint))}>Sign out of KOReader sync</button>
    </>}
    {account === null && <form onSubmit={signIn}>
      <div className={styles.fields}>
      <label>Sync server address
        <input required autoComplete="off" spellCheck={false} placeholder="https://sync.example.org" value={draft.url}
          onChange={(e) => setDraft({ ...draft, url: e.target.value })} />
      </label>
      <label>User name
        <input required autoComplete="off" spellCheck={false} value={draft.user}
          onChange={(e) => setDraft({ ...draft, user: e.target.value })} />
      </label>
      <label>Password
        <input required type="password" autoComplete="off" value={draft.password}
          onChange={(e) => setDraft({ ...draft, password: e.target.value })} />
      </label>
      </div>
      <label className={styles.check}>
        <input type="checkbox" checked={draft.create}
          onChange={(e) => setDraft({ ...draft, create: e.target.checked })} />
        Make this account on the server first
      </label>
      <button type="submit" className={styles.button} disabled={busy}>{busy ? 'Signing in…' : 'Sign in'}</button>
    </form>}
    {error && <p role="alert">{error}</p>}
  </details>
}
