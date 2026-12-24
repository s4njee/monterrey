// Sound and film inside a book's pages (backlog B15.6): they play in place, with the browser's controls.

const isMedia = (element: Element | null | undefined): element is HTMLMediaElement =>
  element?.localName === 'audio' || element?.localName === 'video'

/** The player that was clicked or has the focus: its clicks and keys aren't the reader's. */
export function mediaAt(target: EventTarget | null) {
  const node = target as Node | null
  const element = node?.nodeType === 1 ? node as Element : node?.parentElement
  return element?.closest('audio, video') ?? undefined
}

/** A file's address as one that every player can open; the caller lets it go. */
export async function mediaBlob(src: string, signal?: AbortSignal) {
  const response = await fetch(src, { credentials: 'same-origin', signal })
  if (!response.ok) throw new Error('The book’s recording could not be opened.')
  return URL.createObjectURL(await response.blob())
}

/** What the page offers a player, in its order, without what this browser can't play. */
function sources(media: HTMLMediaElement) {
  const own = media.getAttribute('src')
  const offered = own ? [own] : [...media.querySelectorAll('source[src]')]
    .filter((source) => !source.getAttribute('type') || media.canPlayType(source.getAttribute('type')!))
    .map((source) => source.getAttribute('src')!)
  return offered.map((src) => new URL(src, media.ownerDocument.baseURI).href)
}

/**
 * Looks after the players in a book's frames. One that can't open its file gets it from the reader:
 * WebKit can leave the session out of what a page of the book asks for, and on Linux its players know
 * no address but the web's own. One whose page is left stops, because its controls are gone.
 */
export function watchBookMedia(host: HTMLElement, inBook: (url: string) => boolean) {
  const abort = new AbortController()
  const known = new WeakSet<Document>()
  const helped = new WeakSet<HTMLMediaElement>()
  const urls: string[] = []

  async function help(media: HTMLMediaElement) {
    if (helped.has(media)) return
    helped.add(media)
    for (const src of sources(media)) {
      if (!inBook(src)) continue
      const url = await mediaBlob(src, abort.signal).catch(() => undefined)
      if (abort.signal.aborted) {
        if (url) URL.revokeObjectURL(url)
        return
      }
      if (!url) continue
      urls.push(url)
      // Asked for before it had its sound.
      const wanted = !media.paused
      media.src = url
      media.load()
      if (wanted) media.play().catch(() => {})
      return
    }
  }

  function failed(event: Event) {
    const target = event.target as Element
    const media = isMedia(target) ? target : target.localName === 'source' ? target.parentElement : undefined
    // Of several sources, only the last one's failure matters.
    if (isMedia(media) && (media.error || media.networkState === media.NETWORK_NO_SOURCE)) void help(media)
    else if (isMedia(media)) setTimeout(() => { if (media.networkState === media.NETWORK_NO_SOURCE) void help(media) })
  }

  function sync() {
    for (const frame of host.querySelectorAll('iframe')) {
      const doc = frame.contentDocument
      if (!doc?.body) continue
      if (frame.style.visibility === 'hidden' || frame.getAttribute('aria-hidden') === 'true') pauseAll(doc)
      if (known.has(doc)) continue
      known.add(doc)
      doc.addEventListener('error', failed, { capture: true, signal: abort.signal })
      for (const media of doc.querySelectorAll<HTMLMediaElement>('audio, video')) {
        if (media.error || media.networkState === media.NETWORK_NO_SOURCE) void help(media)
      }
    }
  }
  const observer = new MutationObserver(sync)
  observer.observe(host, { childList: true, subtree: true, attributes: true, attributeFilter: ['style', 'aria-hidden'] })
  host.addEventListener('load', sync, { capture: true, signal: abort.signal })
  sync()
  return () => {
    abort.abort()
    observer.disconnect()
    for (const url of urls) URL.revokeObjectURL(url)
  }
}

function pauseAll(doc: Document) {
  for (const media of doc.querySelectorAll<HTMLMediaElement>('audio, video')) if (!media.paused) media.pause()
}

/** Quiet for the voice that's about to read. */
export function pauseMedia(host: HTMLElement | null) {
  for (const frame of host?.querySelectorAll('iframe') ?? []) if (frame.contentDocument) pauseAll(frame.contentDocument)
}
