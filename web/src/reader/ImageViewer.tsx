import { useEffect, useEffectEvent, useRef, useState, type PointerEvent } from 'react'
import type { Picture } from './epubTaps'
import { closeUp, held, wholeView, zoomed, type Box, type View } from './imageView'
import styles from './reader.module.css'

const step = 1.4
const pan = 80

/** A picture from the book, over the whole window, with zoom (B4.1). */
export function ImageViewer({ picture, close }: { picture: Picture; close: () => void }) {
  const dialog = useRef<HTMLDialogElement>(null)
  const stage = useRef<HTMLDivElement>(null)
  const image = useRef<HTMLImageElement>(null)
  const [view, setView] = useState<View>(wholeView)
  const [failed, setFailed] = useState(false)
  const pointers = useRef(new Map<number, { x: number; y: number }>())

  useEffect(() => {
    const element = dialog.current
    if (element && !element.open) {
      element.showModal()
      element.querySelector<HTMLElement>('[data-close]')?.focus()
    }
    return () => { if (element?.open) element.close() }
  }, [])

  function boxes(): [Box, Box] {
    const screen = { width: stage.current?.clientWidth ?? 0, height: stage.current?.clientHeight ?? 0 }
    return [{ width: image.current?.offsetWidth ?? 0, height: image.current?.offsetHeight ?? 0 }, screen]
  }
  /** A place in the window, measured from the middle of the stage. */
  function fromMiddle(x: number, y: number) {
    const box = stage.current!.getBoundingClientRect()
    return { x: x - box.left - box.width / 2, y: y - box.top - box.height / 2 }
  }
  const zoomBy = (factor: number, at = { x: 0, y: 0 }) => setView((old) => zoomed(old, factor, at, ...boxes()))
  const moveBy = (x: number, y: number) => setView((old) => held({ ...old, x: old.x + x, y: old.y + y }, ...boxes()))

  const wheel = useEffectEvent((event: WheelEvent) => {
    event.preventDefault()
    const distance = event.deltaY * (event.deltaMode === 1 ? 16 : event.deltaMode === 2 ? 400 : 1)
    zoomBy(Math.exp(-distance / (event.ctrlKey ? 120 : 400)), fromMiddle(event.clientX, event.clientY))
  })
  const refit = useEffectEvent(() => setView((old) => held(old, ...boxes())))
  useEffect(() => {
    const element = stage.current
    if (!element) return
    const turned = (event: WheelEvent) => wheel(event)
    const resized = () => refit()
    // React listens for wheel passively, which can't stop the page zooming.
    element.addEventListener('wheel', turned, { passive: false })
    window.addEventListener('resize', resized)
    return () => {
      element.removeEventListener('wheel', turned)
      window.removeEventListener('resize', resized)
    }
  }, [])

  function move(event: PointerEvent) {
    const before = pointers.current.get(event.pointerId)
    if (!before) return
    const now = { x: event.clientX, y: event.clientY }
    const other = [...pointers.current].find(([id]) => id !== event.pointerId)?.[1]
    pointers.current.set(event.pointerId, now)
    if (!other) { moveBy(now.x - before.x, now.y - before.y); return }
    const apart = Math.hypot(before.x - other.x, before.y - other.y)
    if (apart > 0) {
      zoomBy(Math.hypot(now.x - other.x, now.y - other.y) / apart, fromMiddle((now.x + other.x) / 2, (now.y + other.y) / 2))
    }
  }
  const lift = (event: PointerEvent) => { pointers.current.delete(event.pointerId) }

  return <dialog ref={dialog} className={styles.imageViewer} aria-label={picture.caption || 'Picture'}
    onCancel={(event) => { event.preventDefault(); close() }}
    onKeyDown={(event) => {
      if (event.ctrlKey || event.metaKey || event.altKey) return
      if (event.key === 'Escape') close()
      else if (event.key === '+' || event.key === '=') zoomBy(step)
      else if (event.key === '-') zoomBy(1 / step)
      else if (event.key === '0') setView(wholeView)
      else if (event.key === 'ArrowLeft') moveBy(pan, 0)
      else if (event.key === 'ArrowRight') moveBy(-pan, 0)
      else if (event.key === 'ArrowUp') moveBy(0, pan)
      else if (event.key === 'ArrowDown') moveBy(0, -pan)
      else return
      event.preventDefault()
      event.stopPropagation()
    }}>
    <div className={styles.imageStage} ref={stage} data-zoom={view.zoom.toFixed(2)}
      onPointerDown={(event) => {
        if (event.button !== 0) return
        event.currentTarget.setPointerCapture(event.pointerId)
        pointers.current.set(event.pointerId, { x: event.clientX, y: event.clientY })
      }} onPointerMove={move} onPointerUp={lift} onPointerCancel={lift} onLostPointerCapture={lift}
      onDoubleClick={(event) => {
        if (view.zoom > 1) setView(wholeView)
        else zoomBy(closeUp, fromMiddle(event.clientX, event.clientY))
      }}>
      {failed ? <p role="alert">This picture could not be opened.</p>
        : <img ref={image} src={picture.src} alt={picture.caption} draggable={false} onError={() => setFailed(true)}
          style={{ background: picture.paper ?? '#fff', transform: `translate(${view.x}px, ${view.y}px) scale(${view.zoom})` }} />}
    </div>
    {picture.caption && <p className={styles.imageCaption}>{picture.caption}</p>}
    <div className={styles.imageControls}>
      <button type="button" aria-label="Zoom out" disabled={view.zoom <= 1} onClick={() => zoomBy(1 / step)}>−</button>
      <button type="button" aria-label="Zoom in" onClick={() => zoomBy(step)}>+</button>
      <button type="button" aria-label="Close picture" data-close="" onClick={close}>×</button>
    </div>
  </dialog>
}
