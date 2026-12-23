// Single sign-on in the browser (B14.3). The server sends the browser to the provider and
// back; when that fails it comes back with ?sso=, a code to ask the reason with once.
import { useEffect, useState } from 'react'
import { api, ApiError } from './api'

export const singleSignOnPath = '/api/auth/oidc'

/** The question being asked: it can only be asked once, and React may start this twice. */
let asked: Promise<string> | undefined

/** Why coming back from the provider failed, or ''. */
async function readProblem() {
  const url = new URL(location.href)
  const code = url.searchParams.get('sso')
  if (!code) return ''
  url.searchParams.delete('sso')
  history.replaceState(history.state, '', url)
  try {
    await api('POST', `${singleSignOnPath}/finish`, { code })
    return ''
  } catch (e) {
    return e instanceof ApiError ? e.message : 'Can’t reach the server.'
  }
}

export function useSingleSignOnProblem() {
  const [problem, setProblem] = useState('')
  useEffect(() => {
    let left = false
    asked ??= readProblem().finally(() => { asked = undefined })
    void asked.then((text) => { if (!left) setProblem(text) })
    return () => { left = true }
  }, [])
  return problem
}
