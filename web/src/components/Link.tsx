import type { ReactNode } from 'react'
import { navigate } from '../api'

/** A link within the app, followed without loading the page again. */
export function Link({ href, className, children, label, current }: {
  href: string; className?: string; children: ReactNode; label?: string; current?: boolean
}) {
  return <a href={href} className={className} aria-label={label} aria-current={current ? 'page' : undefined} onClick={(e) => {
    if (e.ctrlKey || e.metaKey || e.shiftKey || e.altKey) return
    e.preventDefault()
    navigate(href)
    scrollTo(0, 0)
  }}>{children}</a>
}
