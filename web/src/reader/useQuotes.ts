import { useEffect, useEffectEvent, useState } from 'react'
import { api } from '../api'
import { desktop } from '../platform'
import type { Quote, QuoteInput } from './quotes'

const changed = 'monterrey:quotes-changed'

export function useQuotes(id?: string) {
  const path = desktop && id ? `/api/local/books/${encodeURIComponent(id)}/quotes` : undefined
  const [result, setResult] = useState<{ path: string; items: Quote[] }>()
  const [error, setError] = useState('')
  const [saved, setSaved] = useState(0)
  const [loading, setLoading] = useState(false)
  const [removing, setRemoving] = useState<string>()
  const [revision, reload] = useState(0)
  const update = useEffectEvent(() => reload((value) => value + 1))

  useEffect(() => {
    if (!path) return
    const controller = new AbortController()
    void api<Quote[]>('GET', path, undefined, { signal: controller.signal })
      .then((items) => {
        if (!controller.signal.aborted) { setResult({ path, items }); setError('') }
      })
      .catch((reason: Error) => { if (!controller.signal.aborted) setError(reason.message) })
    return () => controller.abort()
  }, [path, revision])

  useEffect(() => {
    if (!path) return
    const sync = (event: StorageEvent) => { if (event.key === changed && event.newValue?.startsWith(path + ':')) update() }
    window.addEventListener('storage', sync)
    return () => window.removeEventListener('storage', sync)
  }, [path])

  function announce() {
    try { localStorage.setItem(changed, path + ':' + Date.now()) } catch { /* current window still updates */ }
    reload((value) => value + 1)
  }

  async function add(input: QuoteInput) {
    if (!path || loading) return false
    setLoading(true)
    setError('')
    try {
      const quote = await api<Quote>('POST', path, input)
      setResult((old) => ({ path, items: [quote, ...(old?.path === path ? old.items : []).filter((item) => item.id !== quote.id)] }))
      setSaved((previous) => Math.max(Date.now(), previous + 1))
      announce()
      return true
    } catch (reason) {
      setError((reason as Error).message)
      return false
    } finally { setLoading(false) }
  }

  async function remove(quote: Quote) {
    if (!path || removing) return
    setRemoving(quote.id)
    setError('')
    try {
      await api('DELETE', `${path}/${encodeURIComponent(quote.id)}`)
      setResult((old) => old?.path === path ? { path, items: old.items.filter(({ id }) => id !== quote.id) } : old)
      announce()
    } catch (reason) { setError((reason as Error).message) }
    finally { setRemoving(undefined) }
  }

  return { items: result?.path === path ? result?.items : undefined, error, loading, saved, removing, add, remove }
}
