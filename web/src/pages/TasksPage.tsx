import { useCallback, useEffect, useState } from 'react'
import { api, type LogLine, type ServerTask } from '../api'
import { every, filterLog, logFields, nextRun, taskName, took, type LogLevel } from './taskText'
import styles from './pages.module.css'

const text = (error: unknown) => (error instanceof Error ? error.message : String(error))

/** Admin's Tasks page (B14.1): what the server does by itself, with Start, and its log. */
export function TasksPage() {
  return <div className={styles.admin}><TasksSection /><LogSection /></div>
}

function TasksSection() {
  const [tasks, setTasks] = useState<ServerTask[]>()
  const [now, setNow] = useState(() => Date.now())
  const [error, setError] = useState('')
  const [message, setMessage] = useState('')

  const load = useCallback(() => api<ServerTask[]>('GET', '/api/admin/tasks')
    .then((t) => { setTasks(t); setNow(Date.now()); setError('') })
    .catch((e) => setError(text(e))), [])
  const running = tasks?.some((t) => t.running) ?? false
  useEffect(() => {
    void load()
    const timer = setInterval(() => { void load() }, running ? 2000 : 15000)
    return () => clearInterval(timer)
  }, [load, running])

  async function start(t: ServerTask) {
    setMessage('')
    try {
      await api('POST', `/api/admin/tasks/${encodeURIComponent(t.id)}/start`)
      setMessage(`${taskName(t).name}: started.`)
    } catch (e) {
      setMessage(text(e))
    }
    await load()
  }

  return <section data-section="tasks">
    <h2 className="t-section-title">Tasks</h2>
    <p role="status" className={message ? styles.notice : undefined}>{message}</p>
    {error && <p className={styles.errorText} role="alert">{error}</p>}
    {!tasks && !error && <p className="t-caption">Loading…</p>}
    {tasks && <table className={`${styles.table} ${styles.tasksTable}`}>
      <thead><tr><th>Task</th><th>Last run</th><th>Next run</th><th /></tr></thead>
      <tbody>{tasks.map((t) => {
        const { name, does } = taskName(t)
        return <tr key={t.id}>
          <td>{name}<div className="t-caption">{does}</div></td>
          <td>{t.running
            ? <>Running{t.running.total > 0 && `: ${t.running.done.toLocaleString()} of ${t.running.total.toLocaleString()}`}</>
            : t.last
              ? <>{new Date(t.last.startedAt * 1000).toLocaleString()}
                {t.last.tookMs !== undefined && <div className="t-caption">Took {took(t.last.tookMs)}</div>}
                {t.last.error && <div className={styles.errorText}>{t.last.error}</div>}</>
              : 'Not yet'}</td>
          <td>{nextRun(t, now)}{t.every > 0 && <div className="t-caption">Runs {every(t.every)}</div>}</td>
          <td className={styles.rowActions}>
            <button type="button" className={styles.linkButton} disabled={Boolean(t.running)}
              aria-label={`Start: ${name}`} onClick={() => { void start(t) }}>Start</button>
          </td>
        </tr>
      })}</tbody>
    </table>}
    <p className={styles.hint}>Change how often a library is scanned under Admin, in the library’s Advanced settings.</p>
  </section>
}

function LogSection() {
  const [lines, setLines] = useState<LogLine[]>()
  const [level, setLevel] = useState<LogLevel>('all')
  const [words, setWords] = useState('')
  const [error, setError] = useState('')
  const load = useCallback(() => api<{ lines: LogLine[] }>('GET', '/api/admin/logs')
    .then((r) => { setLines(r.lines); setError('') })
    .catch((e) => setError(text(e))), [])
  useEffect(() => { void load() }, [load])
  const shown = filterLog(lines ?? [], level, words)

  return <section data-section="log">
    <div className={styles.sectionHeader}>
      <h2 className="t-section-title">Log</h2>
      <span className={styles.rowActions}>
        <button type="button" className={styles.secondaryButton} onClick={() => { void load() }}>Refresh</button>
        <a className={styles.secondaryButton} href="/api/admin/logs?download=1" download>Download</a>
      </span>
    </div>
    <p className={styles.hint}>
      The last 1,000 lines since the server started, newest first. Passwords, tokens and keys are removed. File names,
      usernames and addresses aren’t, so look through it before you share it.
    </p>
    <div className={styles.inlineForm}>
      <label className={styles.field}>Show
        <select value={level} onChange={(e) => setLevel(e.target.value as LogLevel)}>
          <option value="all">Everything</option>
          <option value="problems">Warnings and errors</option>
        </select>
      </label>
      <label className={styles.field}>With the words
        <input type="search" value={words} onChange={(e) => setWords(e.target.value)} />
      </label>
    </div>
    {error && <p className={styles.errorText} role="alert">{error}</p>}
    {lines && shown.length === 0 && <p>No lines.</p>}
    {shown.length > 0 && <div className={styles.log} role="region" aria-label="Log lines" tabIndex={0}>
      {shown.map((line, i) => <div key={i} data-level={line.level}>
        <span className={styles.logTime}>{line.time ? new Date(line.time).toLocaleString() : ''} {line.level}</span>{' '}
        {line.msg} <span className={styles.logFields}>{logFields(line)}</span>
      </div>)}
    </div>}
  </section>
}
