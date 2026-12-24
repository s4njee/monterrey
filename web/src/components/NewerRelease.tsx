import type { ReactNode } from 'react'
import type { UpdateStatus } from '../api'
import styles from '../pages/pages.module.css'
import { releaseNotes } from '../pages/releaseNotes'

/** A newer release, with what changed: breaking changes come first (B1.7, B1.8). */
export function NewerRelease({ newer, version, of, children }: {
  newer: Pick<NonNullable<UpdateStatus['newer']>, 'version' | 'page' | 'notes'>
  version: string
  of: 'server' | 'app'
  children?: ReactNode
}) {
  return <div className={`${styles.notice} ${styles.release}`}>
    <strong>Cafe {newer.version} is available.</strong> This {of} is {version}.{' '}
    <a className={styles.linkButton} href={newer.page} target="_blank" rel="noreferrer">See the release</a>
    {children}
    {newer.notes && <details>
      <summary>What changed</summary>
      {releaseNotes(newer.notes).map((block, i) => block.kind === 'heading' ? <h3 key={i} className="t-label">{block.text}</h3>
        : block.kind === 'list' ? <ul key={i}>{block.items.map((item, j) => <li key={j}>{item}</li>)}</ul>
        : <p key={i}>{block.text}</p>)}
    </details>}
  </div>
}
