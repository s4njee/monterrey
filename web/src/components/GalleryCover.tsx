import { useEffect, useRef, useState } from 'react'
import { BookCover } from './BookCover'

/** A gallery cover that asks for `lazySrc` only once the card scrolls near view. */
export function GalleryCover({ title, author, src, lazySrc }: {
  title: string
  author?: string
  /** A cover already at hand, used right away. */
  src?: string
  lazySrc?: string
}) {
  const anchor = useRef<HTMLDivElement>(null)
  const [seen, setSeen] = useState(() => typeof IntersectionObserver === 'undefined')

  useEffect(() => {
    if (!anchor.current || src || !lazySrc || seen) return
    const observer = new IntersectionObserver(([entry]) => {
      if (entry?.isIntersecting) {
        setSeen(true)
        observer.disconnect()
      }
    }, { rootMargin: '60px' })
    observer.observe(anchor.current)
    return () => observer.disconnect()
  }, [src, lazySrc, seen])

  return <div aria-hidden="true" ref={anchor}>
    <BookCover title={title} author={author} src={src ?? (seen ? lazySrc : undefined)} />
  </div>
}
