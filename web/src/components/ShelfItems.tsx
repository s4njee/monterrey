import { memo, type CSSProperties } from 'react'
import { detailHref, seriesHref, type BookSummary, type SeriesSummary } from '../api'
import { coverDate } from '../bookDates'
import { readCount, seriesYears } from '../series'
import type { ShelfLayout } from '../shelfView'
import { BookCover } from './BookCover'
import styles from '../pages/pages.module.css'
import extra from '../pages/library.module.css'

function Progress({ label, value }: { label: string; value: number }) {
  return value > 0 ? <div className={styles.shelfTrack} role="progressbar" aria-label={`Progress in ${label}`}
    aria-valuenow={Math.round(value * 100)}>
    <div className={styles.shelfFill} style={{ width: `${value * 100}%` }} />
  </div> : null
}

/** Books chosen on a shelf, to do something with all of them (B10.7). */
export type Selection = { ids: ReadonlySet<string>; toggle: (book: BookSummary) => void }

/** Drawn again only when what it shows changes, so a long shelf can grow quickly. */
const Tile = memo(function Tile({ href, name, hint, artist, art, artTitle, title, detail, progress, layout, done, fresh, chosen, choose }: {
  href: string; name: string; hint: string
  /** The cover's address, and the title and author on one made up for a book without it. */
  artist?: string; art?: string; artTitle?: string
  title: string; detail: string; progress: number
  layout: ShelfLayout; done?: boolean
  /** How many books are new in a series you read (B10.14). */
  fresh?: number
  chosen?: boolean; choose?: () => void
}) {
  const cover = <BookCover key={art ?? href} title={artTitle ?? title} author={artist} src={art} size="grid" />
  if (choose) {
    const box = <span className={extra.check} aria-hidden="true">{chosen ? '✓' : ''}</span>
    return layout === 'list' ? <li className={styles.listItem}>
      <button type="button" className={extra.listChoice} aria-pressed={chosen} aria-label={title} onClick={choose}>
        {box}<span className={styles.listCover} aria-hidden="true">{cover}</span>
        <span className={styles.listText}><span className="t-card-title" dir="auto">{title}</span>
          <span className={`t-caption ${styles.secondary}`}>{detail}</span></span>
      </button>
    </li> : <li className={styles.gridItem}>
      <button type="button" className={extra.tileChoice} aria-pressed={chosen} aria-label={title} title={hint} onClick={choose}>{box}{cover}</button>
      {layout === 'titles' && <span className={styles.tileTitle} aria-hidden="true" dir="auto">{title}</span>}
    </li>
  }
  const badge = fresh ? <span className={extra.newBadge}>{fresh} new</span> : null
  if (layout === 'list') return <li className={styles.listItem}>
    <a href={href}>
      <span className={styles.listCover} aria-hidden="true">{cover}</span>
      <span className={styles.listText}>
        <span className="t-card-title" dir="auto">{title}</span>
        <span className={`t-caption ${styles.secondary}`}>{detail}</span>
      </span>
      {badge}
      <span className={`t-status ${styles.secondary}`}>{done ? 'Read' : progress > 0 ? `${Math.round(progress * 100)}%` : ''}</span>
    </a>
  </li>
  return <li className={styles.gridItem}>
    <a href={href} aria-label={name} title={hint} className={extra.tileLink}>{cover}{badge}</a>
    <Progress label={title} value={progress} />
    {layout === 'titles' && <a href={href} className={styles.tileText} tabIndex={-1} aria-hidden="true">
      <span className={styles.tileTitle} dir="auto">{title}</span>
      {detail && <span className={`t-caption ${styles.secondary}`}>{detail}</span>}
    </a>}
  </li>
})

const shelfStyle = (width: number) => ({ '--cover-w': `${width}px` }) as CSSProperties

/** Books on a shelf, as covers, covers with titles, or a list. `order` is what to read next in. */
export function ShelfItems({ books, layout, coverWidth, label, order, group, row, selection }: {
  books: BookSummary[]; layout: ShelfLayout; coverWidth: number
  label?: (book: BookSummary) => string; order?: string
  /** Series headings between books, for a decade grouped by series. */
  group?: boolean
  /** One line that scrolls sideways, as on the home page. */
  row?: boolean
  selection?: Selection
}) {
  return <ul className={row ? extra.row : layout === 'list' ? styles.shelfList : styles.grid} style={shelfStyle(coverWidth)}>
    {books.flatMap((book, i) => {
      const date = book.month ? coverDate(book) : ''
      const finished = book.state.status === 'finished'
      const detail = label ? (finished ? 'Read' : '')
        : [book.authors[0], layout === 'list' ? coverDate(book) : date].filter(Boolean).join(' · ')
      return [
        ...(group && (i === 0 || books[i - 1].series !== book.series) ? [
          <li key={`series:${book.series ?? ''}:${i}`} className={styles.gridGroup}>
            <h3 className="t-card-title" dir="auto">{book.series || 'Other comics'}</h3>
          </li>] : []),
        <Tile key={book.id} href={detailHref(book.id, order)} name={`Details for ${book.title}`}
          hint={[book.title, date].filter(Boolean).join(' · ')} artist={book.authors[0]} art={book.cover?.small} artTitle={book.title}
          title={label?.(book) ?? book.title} detail={detail} progress={book.state.totalProgression} done={finished} layout={layout}
          chosen={selection?.ids.has(book.id)} choose={selection && (() => selection.toggle(book))} />,
      ]
    })}
  </ul>
}

/** Series on a shelf. */
export function SeriesItems({ series, layout, coverWidth, row }: {
  series: SeriesSummary[]; layout: ShelfLayout; coverWidth: number; row?: boolean
}) {
  return <ul className={row ? extra.row : layout === 'list' ? styles.shelfList : styles.grid} style={shelfStyle(coverWidth)}>
    {series.map((s) => <Tile key={s.id} href={seriesHref(s.id)} name={[s.name, readCount(s), s.new ? `${s.new} new` : ''].filter(Boolean).join(', ')} fresh={s.new} hint={`${s.name} · ${readCount(s)}`}
      art={s.cover?.small}
      title={s.name} detail={[readCount(s), layout === 'list' ? seriesYears(s) : ''].filter(Boolean).join(' · ')}
      progress={s.progression} done={s.finished >= s.books} layout={layout} />)}
  </ul>
}
