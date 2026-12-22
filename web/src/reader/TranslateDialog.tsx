// Asked once, before any text leaves for a translation service (B4.6).
import { useState } from 'react'
import { ReaderDialog } from './ReaderDialog'
import { translateServices, translateText, type TranslateService } from './translate'
import styles from './reader.module.css'

export function TranslateDialog({ text, error, busy, open, close }: {
  text: string; error?: string; busy?: boolean; open: (service: TranslateService) => void; close: () => void
}) {
  const [service, setService] = useState<TranslateService>('google')
  const name = translateServices.find((s) => s.id === service)!.name
  return <ReaderDialog title="Translate" close={close} initialFocus="[data-cancel]">
    <blockquote className={styles.translateText}>{translateText(text)}</blockquote>
    <fieldset className={styles.services}>
      <legend>Translate with</legend>
      {translateServices.map((s) => <label key={s.id}>
        <input type="radio" name="translate-service" checked={service === s.id} onChange={() => setService(s.id)} /> {s.name}
      </label>)}
    </fieldset>
    <p>{name} opens in your browser, and the text you select is sent to it. You won’t be asked again. To change this
      later, open Words from your library.</p>
    {error && <p role="alert">{error}</p>}
    <div className={styles.noticeActions}>
      <button className={styles.control} type="button" data-cancel onClick={close}>Cancel</button>
      <button className={styles.control} type="button" disabled={busy} onClick={() => open(service)}>Open {name}</button>
    </div>
  </ReaderDialog>
}
