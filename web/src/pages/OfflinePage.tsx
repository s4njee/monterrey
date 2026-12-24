import { detailHref, readerHref } from '../api'
import { Link } from '../components/Link'
import { canKeep, offlinePage, removeKept, useKept, useUnsent, type KeptBook } from '../offline/kept'
import { usePrivate } from '../private'
import styles from './pages.module.css'

function sizeText(bytes: number) {
  if (bytes >= 1e9) return `${(bytes / 1e9).toFixed(1)} GB`
  return bytes >= 1e6 ? `${Math.round(bytes / 1e6)} MB` : `${Math.max(1, Math.round(bytes / 1e3))} KB`
}

/** The books kept in this browser, and all there is to open while the server is away (B12.1). */
export function OfflinePage({ away, onRetry }: { away: boolean; onRetry: () => void }) {
  const { unlocked } = usePrivate()
  const kept = useKept()
  const books = kept.filter((b) => unlocked || !b.private)
  const unsent = useUnsent()
  const total = books.reduce((n, b) => n + b.size, 0)
  return <>
    {!away && <a className={styles.navLink} href="/">‹ Library</a>}
    <header className={styles.header}><h1 className="t-screen-title">Offline books</h1></header>
    <div className={styles.rule} />
    {away && <p className={styles.notice} role="status">
      The server can’t be reached. You can read the books kept in this browser.{' '}
      <button type="button" className={styles.linkButton} onClick={onRetry}>Try again</button>
    </p>}
    {unsent > 0 && <p className="t-body">{unsent === 1 ? 'One change waits' : `${unsent} changes wait`} for the server: your places and notes are sent when Cafe is open and can reach it.</p>}
    {books.length > 0 ? <>
      <p className="t-body">{books.length === 1 ? 'One book' : `${books.length} books`}, {sizeText(total)} in this browser.</p>
      <table className={styles.table}>
        <thead><tr><th>Book</th><th>Format</th><th>Size</th><th /></tr></thead>
        <tbody>{books.map((book) => <Row key={book.id} book={book} />)}</tbody>
      </table>
    </> : kept.length === 0 && <p className="t-body">No books are kept in this browser. Open a book’s page and choose Keep for offline.</p>}
    {books.length < kept.length && <p className="t-body">Private books kept here are listed while your private shelves are unlocked.{away && ' That needs the server.'}</p>}
  </>
}

function Row({ book }: { book: KeptBook }) {
  return <tr>
    <td>
      {book.partial ? book.title : <a className={styles.linkButton} href={readerHref(book.id)}>{book.title}</a>}
      {book.authors.length > 0 && <div className="t-caption">{book.authors.join(', ')}</div>}
    </td>
    <td>{book.format.toUpperCase()}</td>
    <td>{book.partial ? 'Not finished' : sizeText(book.size)}</td>
    <td className={styles.rowActions}>
      <a className={styles.linkButton} href={detailHref(book.id)}>{book.partial ? 'Finish' : 'Details'}</a>
      <button type="button" className={styles.linkButton} aria-label={`Remove ${book.title}`}
        onClick={() => { void removeKept(book.id) }}>Remove</button>
    </td>
  </tr>
}

/** Account: installing Cafe and reading offline. */
export function OfflineSection() {
  const { unlocked } = usePrivate()
  const books = useKept().filter((b) => unlocked || !b.private)
  return <section>
    <h2 className="t-section-title">Install and read offline</h2>
    {canKeep ? <>
      <p>Cafe can be installed as an app of its own: with the install button in Chrome’s or Edge’s address bar, or with
        Share → <b>Add to Home Screen</b> or <b>Add to Dock</b> in Safari.</p>
      <p><b>Keep for offline</b> on a book’s page stores it in this browser. {books.length > 0
        ? <Link href={offlinePage} className={styles.linkButton}>{books.length === 1 ? 'See the one kept here' : `See the ${books.length} kept here`}</Link>
        : null}</p>
      <p>Safari removes what a site stored after a week without a visit, unless Cafe is installed.</p>
    </> : <p>Installing Cafe and keeping books for offline need an <b>https://</b> address, and this one isn’t. The
      phone and tablet app keeps books at any address.</p>}
  </section>
}
