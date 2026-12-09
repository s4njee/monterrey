import { useEffect, useState } from 'react'
import { api } from '../api'
import { desktop } from '../platform'
import { localFontId } from './typography'

const endpoint = '/api/local/fonts'
const changed = 'monterrey:local-fonts'
const noticeKey = 'monterrey.fonts-revision'
const max = 12 * 1024 * 1024
export type LocalFont = { id: string; name: string; source?: 'google' }
type Loaded = { family: string; rule: string }

function announce() {
  try { localStorage.setItem(noticeKey, String(Date.now())) } catch { /* current window can still update */ }
  dispatchEvent(new Event(changed))
}

function watch(load: () => void) {
  const sync = (event: StorageEvent) => { if (event.key === noticeKey) load() }
  addEventListener(changed, load)
  addEventListener('storage', sync)
  return () => { removeEventListener(changed, load); removeEventListener('storage', sync) }
}

export function importLocalFont() {
  return api<LocalFont | null>('POST', endpoint, {}).then((font) => {
    if (font) announce()
    return font
  })
}

export function installGoogleFont(id: string) {
  return api<LocalFont>('POST', '/api/local/google-fonts', id).then((font) => {
    announce()
    return font
  })
}

export function removeLocalFont(id: string) {
  return api<void>('DELETE', `${endpoint}/${id}`).then(announce)
}

export function useLocalFonts() {
  const [fonts, setFonts] = useState<LocalFont[]>([])
  useEffect(() => {
    if (!desktop) return
    let active = true
    const load = () => void api<{ fonts: LocalFont[] }>('GET', endpoint).then((result) => {
      if (active) setFonts(result.fonts.filter((font) => localFontId(font.id)))
    }).catch(() => {})
    load()
    const stop = watch(load)
    return () => { active = false; stop() }
  }, [])
  return fonts
}

function asDataUrl(blob: Blob): Promise<string> {
  return new Promise((resolve, reject) => {
    const reader = new FileReader()
    reader.onload = () => resolve(String(reader.result))
    reader.onerror = () => reject(new Error('Could not decode font.'))
    reader.readAsDataURL(blob)
  })
}

export function useLocalFont(id: string | undefined): Loaded | undefined {
  const [loaded, setLoaded] = useState<{ id: string; data: Loaded }>()
  useEffect(() => {
    if (!desktop || !localFontId(id)) return
    let request: AbortController | undefined
    let installed: FontFace | undefined
    const reload = () => {
      request?.abort()
      const controller = request = new AbortController()
      void (async () => {
        const response = await fetch(`${endpoint}/${id}`, { signal: controller.signal, redirect: 'error' })
        if (!response.ok) throw new Error('Font unavailable')
        const blob = await response.blob()
        if (blob.size > max || !['font/ttf', 'font/otf'].includes(blob.type)) throw new Error('Invalid font')
        const family = `Monterrey-${id}`
        const face = await new FontFace(family, await blob.arrayBuffer()).load()
        const data = await asDataUrl(blob)
        if (controller.signal.aborted) return
        if (installed) document.fonts.delete(installed)
        document.fonts.add(face)
        installed = face
        setLoaded({
          id, data: { family, rule: `@font-face{font-family:"${family}";src:url("${data}");font-display:swap}` },
        })
      })().catch(() => {
        if (controller.signal.aborted) return
        if (installed) document.fonts.delete(installed)
        installed = undefined
        setLoaded((current) => current?.id === id ? undefined : current)
      })
    }
    reload()
    const stop = watch(reload)
    return () => {
      request?.abort()
      if (installed) document.fonts.delete(installed)
      stop()
    }
  }, [id])
  return loaded?.id === id ? loaded?.data : undefined
}

export function installFontRule(doc: Document, rule: string | undefined) {
  const existing = doc.head?.querySelector('style[data-monterrey-font]')
  if (!rule) { existing?.remove(); return }
  if (existing?.textContent === rule) return
  const style = existing ?? doc.createElementNS('http://www.w3.org/1999/xhtml', 'style')
  style.setAttribute('data-monterrey-font', '')
  style.textContent = rule
  if (!existing) doc.head?.append(style)
}
