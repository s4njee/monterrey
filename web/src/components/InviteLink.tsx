import { useState } from 'react'
import styles from '../pages/pages.module.css'

/** An invite's whole address, to copy. It is shown once: the server keeps only its digest. */
export function InviteLink({ name, invite }: { name: string; invite: string }) {
  const [copied, setCopied] = useState(false)
  const url = location.origin + invite
  return <span className={styles.invite}>
    <input readOnly value={url} aria-label={`Invite link for ${name}`} onFocus={(event) => event.currentTarget.select()} />
    <button type="button" className={styles.secondaryButton} aria-label={`Copy the invite link for ${name}`} onClick={() => {
      // Without HTTPS there's no clipboard; the link can still be selected.
      navigator.clipboard?.writeText(url).then(() => setCopied(true), () => {})
    }}>{copied ? 'Copied' : 'Copy'}</button>
  </span>
}
