// Moving from Kavita (B11.7): an admin sends a copy of its database, sees what matches the
// books here, says where each reader goes, and only then is anything written.
import { useEffect, useRef, useState } from 'react'
import type { User } from '../api'
import { InviteLink } from '../components/InviteLink'
import { addsText, canMove, choicesOf, forgetKavita, moveKavita, sendKavita, type Move, type MovedReader, type MoveTo } from '../kavita'
import styles from './pages.module.css'

export function KavitaSection({ users, onMoved }: { users: User[]; onMoved: () => void }) {
  const input = useRef<HTMLInputElement>(null)
  const upload = useRef('')
  const work = useRef<AbortController>(undefined)
  const [move, setMove] = useState<Move>()
  const [busy, setBusy] = useState('')
  const [error, setError] = useState('')

  // Leaving the page stops, and takes the copy off the server.
  useEffect(() => () => {
    work.current?.abort()
    if (upload.current) void forgetKavita(upload.current)
  }, [])

  async function run(doing: string, act: (signal: AbortSignal) => Promise<void>) {
    work.current?.abort()
    const mine = work.current = new AbortController()
    setBusy(doing)
    setError('')
    try {
      await act(mine.signal)
    } catch (e) {
      if (!mine.signal.aborted) setError(e instanceof Error ? e.message : String(e))
    } finally {
      if (work.current === mine) setBusy('')
    }
  }

  function drop() {
    const id = upload.current
    upload.current = ''
    if (id) void forgetKavita(id)
  }

  const choose = (file: File) => run('Sending the database…', async (signal) => {
    drop()
    setMove(undefined)
    const id = await sendKavita(file, (sent, phase) => setBusy(phase === 'waiting'
      ? 'Lost the connection. It goes on by itself when the server answers.'
      : `Sending the database… ${Math.floor((sent / Math.max(file.size, 1)) * 100)}%`), signal)
    if (signal.aborted) return void forgetKavita(id)
    upload.current = id
    setBusy('Matching its books with the ones here…')
    try {
      setMove(await moveKavita(id, {}, false, signal))
    } catch (e) {
      drop()
      throw e
    }
  })

  const send = (reader: MovedReader, to: MoveTo) => run('Checking…', async (signal) => {
    if (move) setMove(await moveKavita(upload.current, { ...choicesOf(move), [reader.id]: to }, false, signal))
  })

  const write = () => run('Moving…', async () => {
    if (!move) return
    // Once writing has begun it isn't given up: the invite links come with the answer.
    const done = await moveKavita(upload.current, choicesOf(move), true)
    upload.current = ''
    setMove(done)
    onMoved()
  })

  function cancel() {
    work.current?.abort()
    drop()
    setMove(undefined)
    setBusy('')
    setError('')
  }

  return <section>
    <h2 className="t-section-title">Move from Kavita</h2>
    <p>Bring your readers with their places, Want to Read, collections, reading lists, ratings and notes. Add the same book folders here first, and let them finish scanning.</p>
    <p>Stop Kavita, copy <code>kavita.db</code> from its config folder, and choose the copy. You see what matches before anything is written.</p>
    <input ref={input} type="file" accept=".db" hidden aria-label="Kavita’s database" onChange={(event) => {
      const file = event.currentTarget.files?.[0]
      event.currentTarget.value = ''
      if (file) void choose(file)
    }} />
    {!move && !busy && <button type="button" className={styles.secondaryButton} onClick={() => input.current?.click()}>Choose kavita.db…</button>}
    {busy && <p role="status">{busy}{!move && <>{' '}<button type="button" className={styles.linkButton} onClick={cancel}>Cancel</button></>}</p>}
    {error && <p className={styles.errorText} role="alert">{error}</p>}
    {move && <Result move={move} users={users} busy={Boolean(busy)} send={send} />}
    {move && (move.written
      ? <button type="button" className={styles.secondaryButton} onClick={cancel}>Done</button>
      : <p className={styles.moveActions}>
        <button type="button" className={styles.primaryButton} disabled={Boolean(busy) || !canMove(move)} onClick={() => { void write() }}>Move these readers</button>
        <button type="button" className={styles.secondaryButton} disabled={busy === 'Moving…'} onClick={cancel}>Cancel</button>
      </p>)}
  </section>
}

function Result({ move, users, busy, send }: { move: Move; users: User[]; busy: boolean; send: (r: MovedReader, to: MoveTo) => void }) {
  const invited = move.readers.some((r) => r.invite)
  return <div aria-live="polite">
    <p>{move.written ? 'Moved. ' : 'Nothing has been written yet. '}
      {move.matched.toLocaleString()} of Kavita’s {move.files.toLocaleString()} {move.files === 1 ? 'file is' : 'files are'} here.</p>
    {invited && <p>Send each new reader their link. It works once, for 14 days, and isn’t shown again; you can make another under Readers.</p>}
    <table className={styles.table}>
      <thead><tr><th>In Kavita</th><th>Here</th><th>{move.written ? 'Brought' : 'Would bring'}</th></tr></thead>
      <tbody>{move.readers.map((r) => <tr key={r.id}>
        <td>{r.name}</td>
        <td>{move.written ? <Went reader={r} users={users} /> : <Where reader={r} users={users} busy={busy} send={(to) => send(r, to)} />}</td>
        <td>
          {r.to.skip ? '—' : r.problem ? <span className={styles.errorText}>Can’t be moved: {r.problem}.</span> : addsText(r.adds)}
          {!r.to.skip && r.notHere > 0 && <div className="t-caption">{r.notHere.toLocaleString()} {r.notHere === 1 ? 'place is in a book that isn’t' : 'places are in books that aren’t'} here.</div>}
          {!r.to.skip && r.notice && <div className="t-caption">{r.notice}</div>}
        </td>
      </tr>)}</tbody>
    </table>
    {move.missing.length > 0 && <details className={styles.details}>
      <summary className="t-label">{(move.files - move.matched).toLocaleString()} of Kavita’s files aren’t here</summary>
      <ul>
        {move.missing.map((path) => <li key={path} className={styles.mono}>{path}</li>)}
        {move.files - move.matched > move.missing.length && <li className="t-caption">and {(move.files - move.matched - move.missing.length).toLocaleString()} more</li>}
      </ul>
    </details>}
    {move.differ > 0 && <details className={styles.details}>
      <summary className="t-label">{move.differ.toLocaleString()} {move.differ === 1 ? 'file is' : 'files are'} in another series here</summary>
      <p className="t-caption">Nothing is renamed or moved. To change a book’s series here, edit its details.</p>
      <table className={styles.table}>
        <thead><tr><th>File</th><th>In Kavita</th><th>Here</th></tr></thead>
        <tbody>{move.differences.map((d) => <tr key={`${d.path}\n${d.here}`}>
          <td className={styles.mono}>{d.path}</td><td>{d.kavita}</td><td>{d.here || 'On its own'}</td>
        </tr>)}</tbody>
      </table>
      {move.differ > move.differences.length && <p className="t-caption">and {(move.differ - move.differences.length).toLocaleString()} more</p>}
    </details>}
  </div>
}

function Went({ reader: r, users }: { reader: MovedReader; users: User[] }) {
  if (r.to.skip) return <>Left out</>
  const name = r.to.create ?? users.find((u) => u.id === r.to.user)?.username ?? r.name
  return <>{name}{r.invite && <InviteLink name={name} invite={r.invite} />}</>
}

function Where({ reader: r, users, busy, send }: { reader: MovedReader; users: User[]; busy: boolean; send: (to: MoveTo) => void }) {
  const [name, setName] = useState(r.to.create ?? '')
  const value = r.to.skip ? 'skip' : r.to.user ? String(r.to.user) : 'create'
  const settle = () => { if (name.trim() !== r.to.create) send({ create: name.trim() }) }
  return <span className={styles.moveTo}>
    <select value={value} disabled={busy} aria-label={`Where ${r.name} goes`} onChange={(event) => {
      const to = event.currentTarget.value
      if (to === 'create') {
        const fresh = name || r.name.replace(/[^A-Za-z0-9._-]/g, '')
        setName(fresh)
        send({ create: fresh })
      } else send(to === 'skip' ? { skip: true } : { user: Number(to) })
    }}>
      <option value="create">A new reader</option>
      {users.map((u) => <option key={u.id} value={u.id}>{u.username}</option>)}
      <option value="skip">Leave out</option>
    </select>
    {value === 'create' && <input value={name} disabled={busy} aria-label={`Username for ${r.name}`} maxLength={32}
      onChange={(event) => setName(event.target.value)} onBlur={settle}
      onKeyDown={(event) => { if (event.key === 'Enter') event.currentTarget.blur() }} />}
  </span>
}
