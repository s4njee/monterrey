// The reading aids in the settings panel (backlog B3.11, B3.12).
import { useReducedMotion } from '../inputSettings'
import { rulerMost, setReadingAids, turnChoices, useReadingAids, type Turn } from './readingAids'
import styles from './reader.module.css'

export function ReadingAidControls({ ruler, scrolls }: {
  /** Whether the text can have a ruler. */
  ruler: boolean
  /** Whether the pages scroll rather than turn. */
  scrolls: boolean
}) {
  const aids = useReadingAids()
  const still = useReducedMotion()
  return <>
    {!scrolls && <label className={styles.option}>Page turn
      <select data-setting="page-turn" value={aids.turn} onChange={(e) => setReadingAids({ turn: e.target.value as Turn })}>
        {(Object.keys(turnChoices) as Turn[]).map((id) => <option key={id} value={id}>{turnChoices[id]}</option>)}
      </select>
    </label>}
    {!scrolls && still && aids.turn === 'slide' && <p className="t-caption">Pages turn at once while motion is reduced.</p>}
    {ruler && <label className={styles.option}>Reading ruler
      <select data-setting="ruler" value={aids.ruler} onChange={(e) => setReadingAids({ ruler: Number(e.target.value) })}>
        <option value={0}>Off</option>
        {Array.from({ length: rulerMost }, (_, i) => <option key={i} value={i + 1}>{i ? `${i + 1} lines` : '1 line'}</option>)}
      </select>
    </label>}
    {ruler && aids.ruler > 0 && <p className="t-caption">The rest of the page is dimmed. Move the ruler with the up and down keys, or a tap on a line.</p>}
    {scrolls && <label className={styles.check}><input type="checkbox" data-setting="auto-scroll" checked={aids.scroll}
      onChange={(e) => setReadingAids({ scroll: e.target.checked })} /> Automatic scrolling</label>}
    {scrolls && aids.scroll && <p className="t-caption">Start, pause and change the speed at the bottom of the page. Space starts and pauses too.</p>}
  </>
}
