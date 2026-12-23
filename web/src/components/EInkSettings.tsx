import { refreshChoices, setEInk, useEInk } from '../eInk'

/** The switch for e-ink screens (B12.7), on the Account page and in the desktop's settings. */
export function EInkSettings({ field }: { field?: string }) {
  const { on, every } = useEInk()
  return <>
    <label className={field}>
      <input type="checkbox" checked={on} onChange={(event) => setEInk({ on: event.target.checked })} />
      {' '}This is an e-ink screen
    </label>
    <p className="t-caption">Everything is black on white and nothing moves, on this device only.</p>
    {on && <label className={field}>
      Redraw the whole screen while reading{' '}
      <select value={every} onChange={(event) => setEInk({ every: Number(event.target.value) })}>
        {refreshChoices.map((turns) => <option key={turns} value={turns}>
          {turns === 0 ? 'Never' : turns === 1 ? 'Every turn' : `Every ${turns} turns`}
        </option>)}
      </select>
    </label>}
  </>
}
