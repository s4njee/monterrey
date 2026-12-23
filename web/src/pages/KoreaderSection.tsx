import { useEffect, useState } from 'react'
import { koreaderAccount, makeKoreaderPassword, removeKoreaderPassword, type KoreaderAccount } from '../koreader'
import styles from './pages.module.css'

/** Account: a password for KOReader's progress sync (B12.2). */
export function KoreaderSection() {
  const [account, setAccount] = useState<KoreaderAccount>()
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  useEffect(() => { koreaderAccount().then(setAccount).catch((e: Error) => setError(e.message)) }, [])

  async function run(act: () => Promise<KoreaderAccount>) {
    setBusy(true)
    setError('')
    try { setAccount(await act()) } catch (e) { setError((e as Error).message) } finally { setBusy(false) }
  }

  const used = account?.key?.lastUsedAt
  return <section>
    <h2 className="t-section-title">KOReader</h2>
    <p>E-readers with KOReader can send Cafe your place in a book. The book’s page here then offers to open there. The file must be the same on both, such as one downloaded from Cafe’s catalog.</p>
    {account && <>
      <p>In KOReader, open <b>Progress sync</b>, set <b>Custom sync server</b> to <code>{location.origin}/kosync</code> and
        log in as <b>{account.username}</b> with a password made here. Your Cafe password doesn’t work there.</p>
      {account.password && <div className={styles.notice}>
        <label className={styles.field}>Type this password in KOReader. It won’t be shown again.
          <input className={styles.mono} type="text" readOnly autoComplete="off" spellCheck={false} value={account.password}
            onFocus={(event) => event.currentTarget.select()} />
        </label>
      </div>}
      {account.key && !account.password && <p>{used ? `Last used ${new Date(used * 1000).toLocaleString()}.` : 'KOReader hasn’t used its password yet.'}</p>}
      <p>
        <button type="button" className={styles.secondaryButton} disabled={busy} onClick={() => { void run(makeKoreaderPassword) }}>
          {account.key ? 'Make a new password' : 'Make a KOReader password'}</button>{' '}
        {account.key && <button type="button" className={styles.linkButton} disabled={busy} onClick={() => { void run(removeKoreaderPassword) }}>Turn off</button>}
      </p>
    </>}
    {error && <p className={styles.errorText} role="alert">{error}</p>}
  </section>
}
