import { useEffect, useState } from 'react'
import type { PdfOutlineEntry } from './pdfOutline'
import styles from './reader.module.css'

const groupSize = 100

function Outline({ entries, page, jump }: { entries: PdfOutlineEntry[]; page: number; jump: (page: number) => void }) {
  return <ul className={styles.pdfOutline}>{entries.map((entry) =>
    <OutlineBranch key={entry.id} entry={entry} page={page} jump={jump} />)}</ul>
}

function OutlineBranch({ entry, page, jump }: { entry: PdfOutlineEntry; page: number; jump: (page: number) => void }) {
  const [expanded, setExpanded] = useState(false)
  const target = entry.page
  return <li>
    <div className={styles.pdfOutlineRow}>
      {target === undefined ? <span>{entry.title}</span> :
        <button type="button" className={styles.control} aria-current={target === page ? 'page' : undefined}
          onClick={() => jump(target)}>{entry.title} <span>· Page {target}</span></button>}
      {entry.children.length > 0 && <button type="button" className={styles.control}
        aria-label={`${expanded ? 'Collapse' : 'Expand'} ${entry.title}`} aria-expanded={expanded}
        onClick={() => setExpanded(!expanded)}>{expanded ? '−' : '+'}</button>}
    </div>
    {expanded && <Outline entries={entry.children} page={page} jump={jump} />}
  </li>
}

export function PdfContents({ outline, page, total, jump }: {
  outline: () => Promise<PdfOutlineEntry[]>; page: number; total: number; jump: (page: number) => void
}) {
  const [entries, setEntries] = useState<PdfOutlineEntry[]>()
  const [group, setGroup] = useState(Math.floor((page - 1) / groupSize))
  useEffect(() => {
    let active = true
    void outline().then((items) => { if (active) setEntries(items) })
    return () => { active = false }
  }, [outline])
  if (!entries) return <p role="status">Loading PDF contents…</p>
  if (entries.length) return <Outline entries={entries} page={page} jump={jump} />

  const first = group * groupSize + 1
  const count = Math.min(groupSize, total - first + 1)
  return <div>
    <p>This PDF has no usable outline. Choose a page.</p>
    {total > groupSize && <div className={styles.noticeActions}>
      <button className={styles.control} type="button" disabled={first === 1} onClick={() => setGroup(group - 1)}>Previous pages</button>
      <span role="status">Pages {first}–{first + count - 1} of {total}</span>
      <button className={styles.control} type="button" disabled={first + count > total} onClick={() => setGroup(group + 1)}>Next pages</button>
    </div>}
    <ul className={styles.pdfOutline} aria-label="PDF page list">
      {Array.from({ length: count }, (_, i) => first + i).map((n) => <li key={n}>
        <button className={styles.control} type="button" aria-current={n === page ? 'page' : undefined} onClick={() => jump(n)}>Page {n}</button>
      </li>)}
    </ul>
  </div>
}
