import type { Decades } from '../api'
import { yearsOf, type DecadeOrder } from '../decades'
import styles from './decadeRow.module.css'


/**
 * Browse comics by decade (backlog-comics C3.2): a row of decades with their counts,
 * then, in a decade, In order (as published) or By series, and a year to jump to.
 */
export function DecadeRow({ decades, decade, year, order, onChange }: {
  decades: Decades
  decade: string
  year: string
  /** Undefined in a search, whose results are a list (B9.3). */
  order?: DecadeOrder
  onChange: (change: { decade?: string; year?: string; order?: DecadeOrder }) => void
}) {
  const count = (n: number) => n.toLocaleString()
  return <nav className={styles.decades} aria-label="Comics by decade">
    <div className={styles.row}>
      <button type="button" aria-pressed={!decade} onClick={() => onChange({ decade: '', year: '' })}>All</button>
      {decades.decades.map(({ decade: d, count: n }) => <button key={d} type="button"
        aria-pressed={decade === String(d)} aria-label={`${d}s, ${count(n)} ${n === 1 ? 'comic' : 'comics'}`}
        onClick={() => onChange({ decade: String(d), year: '' })}>
        {d}s <span>{count(n)}</span>
      </button>)}
      {decades.undated > 0 && <button type="button" aria-pressed={decade === 'undated'}
        aria-label={`Undated, ${count(decades.undated)} ${decades.undated === 1 ? 'comic' : 'comics'}`}
        onClick={() => onChange({ decade: 'undated', year: '' })}>
        Undated <span>{count(decades.undated)}</span>
      </button>}
    </div>
    {decade && decade !== 'undated' && <div className={styles.row}>
      {order && <div className={styles.order} role="group" aria-label="Show">
        <button type="button" aria-pressed={order === 'published'} onClick={() => onChange({ order: 'published' })}>In order</button>
        <button type="button" aria-pressed={order === 'grouped'} onClick={() => onChange({ order: 'grouped' })}>By series</button>
      </div>}
      <div className={styles.years} role="group" aria-label="Year">
        <button type="button" aria-pressed={!year} onClick={() => onChange({ year: '' })}>All years</button>
        {yearsOf(decade).map((y) => <button key={y} type="button" aria-pressed={year === y}
          onClick={() => onChange({ year: y })}>{y}</button>)}
      </div>
    </div>}
  </nav>
}
