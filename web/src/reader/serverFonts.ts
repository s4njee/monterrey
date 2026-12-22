// Fonts an admin uploaded for everyone on the server (backlog B3.9). A reader
// picks one as "server:<id>"; the book's pages load it from /api/fonts/<id>.
import { useEffect, useState } from 'react'
import { api } from '../api'

export type ServerFont = { id: string; family: string; format: 'ttf' | 'otf' | 'woff2'; size: number; createdAt: number }
export type ServerFontChoice = `server:${string}`

export const serverFontId = (font: string | undefined) =>
  font && /^server:[0-9a-f]{16}$/.test(font) ? font.slice('server:'.length) : undefined

/** The CSS family a server font goes by: unique, so it can't clash with a book's own. */
export const serverFontFamily = (id: string) => `cafe-font-${id}`

const formats = { ttf: 'truetype', otf: 'opentype', woff2: 'woff2' } as const

/** The @font-face for a server font, for the reader's pages and the font list. */
export function serverFontRule(font: Pick<ServerFont, 'id' | 'format'>, origin = location.origin) {
  return `@font-face{font-family:"${serverFontFamily(font.id)}";src:url("${origin}/api/fonts/${font.id}") format("${formats[font.format]}");font-display:swap}`
}

let cached: ServerFont[] | undefined
let loading: Promise<ServerFont[]> | undefined
const listeners = new Set<(fonts: ServerFont[]) => void>()

/** Loads the list again, e.g. after an admin uploads or removes a font. */
export function refreshServerFonts() {
  // The desktop reads its own fonts (B3.2), not a server's.
  if (typeof window === 'undefined' || window.__MONTERREY_DESKTOP__) return Promise.resolve([])
  loading = api<{ fonts: ServerFont[] }>('GET', '/api/fonts').then(({ fonts }) => {
    cached = fonts
    // The list shows each family in its own face.
    let style = document.head.querySelector<HTMLStyleElement>('style[data-server-fonts]')
    if (!style) {
      style = document.createElement('style')
      style.setAttribute('data-server-fonts', '')
      document.head.append(style)
    }
    style.textContent = fonts.map((f) => serverFontRule(f)).join('\n')
    listeners.forEach((listener) => listener(fonts))
    return fonts
  }).catch(() => cached ?? [])
  return loading
}

/** The uploaded fonts; undefined until the list has loaded. */
export function useServerFonts() {
  const [fonts, setFonts] = useState(cached)
  useEffect(() => {
    listeners.add(setFonts)
    if (!cached && !loading) void refreshServerFonts()
    return () => { listeners.delete(setFonts) }
  }, [])
  return fonts
}
