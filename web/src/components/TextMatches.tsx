import { detailHref, readerHref, type BookSummary } from '../api'
import { coverDate } from '../bookDates'
import styles from '../pages/pages.module.css'

/** Books with the places in them where the words searched for are. */
export function TextMatches({ books }: { books: BookSummary[] }) {
  return <ul className={styles.textSearchResults}>
    {books.map((book) => <li key={book.id}>
      <a className="t-card-title" href={detailHref(book.id)}>{book.title}</a>
      {(book.authors.length > 0 || book.month) && <p className="t-caption">
        {[book.authors.join(', '), book.month ? coverDate(book) : ''].filter(Boolean).join(' · ')}</p>}
      {book.textMatches?.length ? <ul>
        {book.textMatches.map(({ snippet, locator }, i) => <li key={i}>
          <a href={readerHref(book.id, { locator })}>
            {book.format === 'pdf' && <span className="t-caption">Page {locator.locations?.position} · </span>}
            {snippet.before}<mark>{snippet.highlight}</mark>{snippet.after}
          </a>
        </li>)}
      </ul> : null}
    </li>)}
  </ul>
}
