import { useEffect, useState, type ComponentType, type ReactNode } from 'react'

/** A component whose script is fetched when it's needed, like React's lazy, for what a reader waits
 *  for: once React has shown a Suspense fallback, it keeps it up for 300 ms however soon the script
 *  comes, and a book has two scripts (backlog B14.8). Call load() early to fetch it beside other
 *  requests. */
export function onDemand<P extends object>(fetchIt: () => Promise<ComponentType<P>>, waiting: ReactNode) {
  let ready: ComponentType<P> | undefined
  let asked: Promise<ComponentType<P>> | undefined
  function load() {
    asked ??= fetchIt().then((component) => ready = component)
    asked.catch(() => { asked = undefined }) // the next one to need it tries again
    return asked
  }
  function OnDemand(props: P) {
    const [Component, setComponent] = useState(() => ready)
    const [failure, setFailure] = useState<{ error: unknown }>()
    useEffect(() => {
      if (Component) return
      let here = true
      load().then((loaded) => { if (here) setComponent(() => loaded) }, (error: unknown) => { if (here) setFailure({ error }) })
      return () => { here = false }
    }, [Component])
    if (failure) throw failure.error
    return Component ? <Component {...props} /> : waiting
  }
  return Object.assign(OnDemand, { load })
}
