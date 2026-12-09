import { useId } from 'react'
import styles from './reader.module.css'

export const finishPrompt = 'You reached the last page.'

export function resumePrompt(offer: { locator: { locations?: { position?: number } }; deviceName?: string }) {
  const page = offer.locator.locations?.position
  const device = offer.deviceName || 'another device'
  return page ? `Continue from page ${page} on ${device}?` : `Continue from ${device}?`
}

export function ResumeNotice({ offer, jump, stay }: {
  offer: { locator: { locations?: { position?: number } }; deviceName?: string }
  jump: () => void
  stay: () => void
}) {
  const prompt = useId()
  return <>
    <p id={prompt}>{resumePrompt(offer)}</p>
    <div className={styles.noticeActions}>
      <button type="button" className={styles.control} onClick={jump} aria-describedby={prompt}>Jump</button>
      <button type="button" className={styles.control} onClick={stay} aria-describedby={prompt}>Stay</button>
    </div>
  </>
}

export function FinishNotice({ finish, later, error }: { finish: () => void; later: () => void; error?: string }) {
  const prompt = useId()
  return <>
    <p id={prompt}>{finishPrompt}</p>
    {error && <p role="alert">{error}</p>}
    <div className={styles.noticeActions}>
      <button type="button" className={styles.control} onClick={finish} aria-describedby={prompt}>Mark as finished</button>
      <button type="button" className={styles.control} onClick={later} aria-describedby={prompt}>Later</button>
    </div>
  </>
}
