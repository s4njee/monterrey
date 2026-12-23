// Private shelves (B14.10): books and libraries a reader keeps out of home, lists, search
// and history until they give their PIN. The server does the hiding, and Monterrey Desktop
// for the copy it keeps; this holds what the pages show about it.
import { createContext, useCallback, useContext, useEffect, useState } from 'react'
import { api } from './api'
import { markPrivate } from './offline/kept'

export type PrivateState = {
  on: boolean
  unlocked: boolean
  /** Only while unlocked. */
  books?: string[]
  libraries?: number[]
  /** Which of the books asked about are private. */
  private?: string[]
}

export type PrivateShelves = PrivateState & {
  /** Changes whenever what the lists hold may have, so that they're read again. */
  version: number
  /** Sends a change, and shows what it leads to. */
  send: (method: string, path: '' | '/unlock' | '/lock' | '/off', body?: unknown) => Promise<void>
}

const off: PrivateState = { on: false, unlocked: false }

export const Private = createContext<PrivateShelves>({ ...off, version: 0, send: () => Promise.resolve() })

export const usePrivate = () => useContext(Private)

/** How long shelves stay unlocked without use, as on the server. */
const unlockedFor = 30 * 60_000

/** `account` is who is signed in, or undefined where nobody can keep shelves private. */
export function usePrivateShelves(account: string | undefined): PrivateShelves {
  const [held, setHeld] = useState<{ account?: string; state: PrivateState }>({ state: off })
  const state = account !== undefined && held.account === account ? held.state : off
  const [version, setVersion] = useState(0)
  const show = useCallback((next: PrivateState) => {
    void markPrivate().catch(() => {}) // Tried again when the window is next used.
    setHeld((old) => {
      if (old.state.on !== next.on || old.state.unlocked !== next.unlocked) setVersion((v) => v + 1)
      return { account, state: next }
    })
  }, [account])

  useEffect(() => {
    if (account === undefined) return
    let left = false
    // A server from before this feature answers 404: nothing is private there.
    const load = () => { api<PrivateState>('GET', '/api/me/private').then((s) => { if (!left) show(s) }).catch(() => {}) }
    load()
    addEventListener('focus', load)
    return () => {
      left = true
      removeEventListener('focus', load)
    }
  }, [account, show])

  // What's on the screen goes too, once nobody has used it for long enough.
  useEffect(() => {
    if (!state.unlocked) return
    let timer = 0
    const check = () => {
      api<PrivateState>('GET', '/api/me/private').then(show).catch(() => {})
      wait()
    }
    const wait = () => {
      clearTimeout(timer)
      timer = window.setTimeout(check, unlockedFor + 1000)
    }
    wait()
    addEventListener('pointerdown', wait)
    addEventListener('keydown', wait)
    return () => {
      clearTimeout(timer)
      removeEventListener('pointerdown', wait)
      removeEventListener('keydown', wait)
    }
  }, [state.unlocked, show])

  const send = useCallback(async (method: string, path: string, body?: unknown) => {
    show(await api<PrivateState>(method, `/api/me/private${path}`, body))
  }, [show])
  return { ...state, version, send }
}
