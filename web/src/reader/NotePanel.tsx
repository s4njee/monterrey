import { ReaderDialog } from './ReaderDialog'
import styles from './reader.module.css'

/** A footnote or endnote over the page it's marked on (B4.1). */
export function NotePanel({ text, go, close }: { text: string; go?: () => void; close: () => void }) {
  return <ReaderDialog title="Note" preview dismissable close={close}>
    <div className={styles.footnote} tabIndex={0} role="group" aria-label="Note text">
      {text.split('\n\n').map((paragraph, i) => <p key={i}>{paragraph}</p>)}
    </div>
    {go && <div className={styles.noticeActions}>
      <button type="button" className={styles.control} onClick={go}>Go to note</button>
    </div>}
  </ReaderDialog>
}
