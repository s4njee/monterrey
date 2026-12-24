import { useEffect, useId, useRef, useState, type ReactNode } from 'react'
import styles from './reader.module.css'

/** A modal panel. `preview` docks it at the bottom over a clear backdrop, so
 *  changes (e.g. reading settings) can be seen live on the page behind it.
 *  `dismissable` also closes it with a click beside it. */
export function ReaderDialog({ title, children, close, preview, wide, dismissable, initialFocus }: {
  title: string; children: ReactNode; close: () => void; preview?: boolean; wide?: boolean; dismissable?: boolean
  initialFocus?: string
}) {
  const ref = useRef<HTMLDialogElement>(null)
  const id = useId()
  const [opener] = useState(() => document.activeElement)
  useEffect(() => {
    const dialog = ref.current
    if (dialog && !dialog.open) {
      dialog.showModal()
      if (initialFocus) dialog.querySelector<HTMLElement>(initialFocus)?.focus()
    }
    return () => {
      if (dialog?.open) dialog.close()
      // React has already taken the dialog out, so the browser doesn't give the focus back itself.
      if (document.activeElement === document.body && opener?.isConnected) (opener as HTMLElement).focus?.({ preventScroll: true })
    }
  }, [initialFocus, opener])
  return <dialog ref={ref} className={`${styles.dialog} ${preview ? styles.previewDialog : wide ? styles.wideDialog : ''}`} aria-labelledby={id}
    onClick={dismissable ? (event) => {
      if (event.target !== event.currentTarget) return // The dialog's own padding is inside its box.
      const box = event.currentTarget.getBoundingClientRect()
      if (event.clientX < box.left || event.clientX > box.right || event.clientY < box.top || event.clientY > box.bottom) close()
    } : undefined}
    onKeyDownCapture={(event) => {
      // WebKit's search field may consume Escape before the native dialog
      // receives cancel. Escape should dismiss any of our reader panels.
      // A dialog opened from this one closes first, on its own.
      if ((event.target as Element).closest('dialog') !== event.currentTarget) return
      if (event.key === 'Escape' && !event.nativeEvent.isComposing) {
        event.preventDefault()
        event.stopPropagation()
        close()
      }
    }} onCancel={(event) => {
    event.preventDefault()
    close()
  }}>
    <div className={styles.dialogHeader}>
      <h2 id={id} className="t-section-title">{title}</h2>
      <button type="button" className={styles.control} aria-label="Close dialog" onClick={close}>×</button>
    </div>
    {children}
  </dialog>
}
