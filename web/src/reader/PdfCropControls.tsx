// Cropping a PDF's margins (backlog B6.4): the switch in the reading settings and the window that sets it by hand.
import { useState, type ReactNode } from 'react'
import type { Crop } from './comicEdges'
import { cropLeast, moveSide, type PdfCrop, type SavedCrop } from './pdfCrop'
import { ReaderDialog } from './ReaderDialog'
import styles from './reader.module.css'

const sides = [
  { side: 'top', label: 'Top' }, { side: 'bottom', label: 'Bottom' },
  { side: 'left', label: 'Left' }, { side: 'right', label: 'Right' },
] as const
/** How much is cut from a side, as a fraction of the page. */
const cut = (crop: Crop, side: keyof Crop) => side === 'left' || side === 'top' ? crop[side] : 1 - crop[side]

export function PdfCropControls({ saved, change, find, page, pageCount, picture }: {
  saved: SavedCrop | undefined
  change: (saved: SavedCrop) => void
  find: () => Promise<PdfCrop>
  page: number
  pageCount: number
  /** A whole page, uncropped, `width` pixels wide. */
  picture: (page: number, width: number) => ReactNode
}) {
  const [open, setOpen] = useState(false)
  const [finding, setFinding] = useState(false)
  const [failed, setFailed] = useState(false)
  async function findText() {
    setFinding(true)
    setFailed(false)
    try {
      change({ on: true, byHand: false, crop: await find() })
    } catch { setFailed(true) }
    setFinding(false)
  }
  return <>
    <label className={styles.check}>
      <input type="checkbox" data-setting="pdf-crop" checked={saved?.on ?? false} disabled={finding} onChange={(event) => {
        if (saved) change({ ...saved, on: event.target.checked })
        else void findText()
      }} /> Crop the margins
    </label>
    {finding && <p role="status" className="t-caption">Finding the text…</p>}
    {failed && <p role="alert" className="t-caption">The pages could not be read. Try again.</p>}
    {saved?.on && <button type="button" className={styles.control} data-open="pdf-crop" aria-haspopup="dialog"
      onClick={() => setOpen(true)}>Adjust the margins…</button>}
    {open && saved && <CropWindow saved={saved} change={change} find={findText} finding={finding} page={page}
      pageCount={pageCount} picture={picture} close={() => setOpen(false)} />}
  </>
}

function CropWindow({ saved, change, find, finding, page, pageCount, picture, close }: {
  saved: SavedCrop; change: (saved: SavedCrop) => void; find: () => void; finding: boolean
  page: number; pageCount: number; picture: (page: number, width: number) => ReactNode; close: () => void
}) {
  const [side, setSide] = useState<'odd' | 'even'>(page % 2 === 1 ? 'odd' : 'even')
  const { crop } = saved
  const shown = crop[side]
  // The page being read, or the one beside it on the other side.
  const sample = (page % 2 === 1) === (side === 'odd') ? page : page < pageCount ? page + 1 : page - 1
  const set = (next: Partial<PdfCrop>) => change({ on: true, byHand: true, crop: { ...crop, ...next } })
  const percent = (n: number) => `${(n * 100).toFixed(2)}%`
  return <ReaderDialog title="Crop the margins" close={close}>
    <div className={styles.cropWindow}>
      {pageCount > 1 && <div className={styles.segmented} role="radiogroup" aria-label="Pages">
        {(['odd', 'even'] as const).map((which) => <button key={which} type="button" role="radio" aria-checked={side === which}
          onClick={() => setSide(which)}>{which === 'odd' ? 'Odd pages' : 'Even pages'}</button>)}
      </div>}
      <div className={styles.cropPicture} data-crop-preview={side}>
        {picture(sample, 200)}
        <span className={styles.cropFrame} style={{
          left: percent(shown.left), top: percent(shown.top),
          width: percent(shown.right - shown.left), height: percent(shown.bottom - shown.top),
        }} />
      </div>
      <div className={styles.cropSides}>
        {sides.map(({ side: edge, label }) => <label key={edge} className={styles.option}>{label}
          <span>{(cut(shown, edge) * 100).toFixed(1)}%</span>
          <input type="range" min={0} max={1 - cropLeast} step={0.005} value={cut(shown, edge)} data-crop-side={edge}
            aria-valuetext={`${(cut(shown, edge) * 100).toFixed(1)}% cut`} onChange={(event) => {
              const by = Number(event.target.value)
              set({ [side]: moveSide(shown, edge, edge === 'left' || edge === 'top' ? by : 1 - by) })
            }} />
        </label>)}
      </div>
      {crop.whole.length > 0 && <p className="t-caption">
        {crop.whole.length === 1 ? `Page ${crop.whole[0]} is` : `Pages ${crop.whole.join(', ')} are`} shown whole: a picture
        fills {crop.whole.length === 1 ? 'it' : 'them'}.
      </p>}
      <div className={styles.zoomButtons}>
        {pageCount > 1 && <button type="button" className={styles.control} onClick={() => set({ odd: shown, even: shown })}>
          Use for all pages</button>}
        <button type="button" className={styles.control} disabled={finding} onClick={find}>
          {finding ? 'Finding the text…' : 'Find the text again'}</button>
      </div>
      <p className="t-caption">Only what you see changes, on this device. The file stays as it is.</p>
    </div>
  </ReaderDialog>
}
