import { useState, type ReactNode } from 'react'
import { ReaderDialog } from './ReaderDialog'
import type { ComicPage } from './comicPages'
import styles from './reader.module.css'

const batch = 24

export function ComicThumbnails({ pages, index, preview, jump, close }: {
  pages: ComicPage[]; index: number; preview: (page: ComicPage) => ReactNode
  jump: (index: number) => void; close: () => void
}) {
  const [start, setStart] = useState(Math.floor(index / batch) * batch)
  const visible = pages.slice(start, start + batch)
  return <ReaderDialog title="Page thumbnails" close={close}>
    {pages.length > batch && <div className={styles.noticeActions}>
      <button type="button" className={styles.control} disabled={start === 0} onClick={() => setStart(start - batch)}>Previous pages</button>
      <span role="status">Pages {start + 1}–{start + visible.length} of {pages.length}</span>
      <button type="button" className={styles.control} disabled={start + batch >= pages.length} onClick={() => setStart(start + batch)}>Next pages</button>
    </div>}
    <ul className={styles.comicThumbnails}>
      {visible.map((page) => <li key={page.index}>
        <button className={styles.control} type="button" aria-current={page.index === index ? 'page' : undefined}
          onClick={() => { jump(page.index); close() }}>
          <span aria-hidden="true">{preview(page)}</span>Page {page.index + 1}
        </button>
      </li>)}
    </ul>
  </ReaderDialog>
}
