import { HttpFetcher, HttpResource, type Link } from '@readium/shared'
import { removeActiveContent, restrictBookPage } from './bookContent'

export function bookAsset(value: string, base: string, root: URL): URL | undefined {
  if (!value.trim() || value.trim().startsWith('#')) return
  try {
    const url = new URL(value, base)
    if (url.origin === root.origin && !url.username && !url.password &&
      url.pathname.startsWith(root.pathname)) return url
  } catch { /* keep the original malformed reference */ }
}

// Tokenize just resource references. Preserve all other strings, comments,
// media queries and descriptors verbatim.
const cssTokens = /\/\*[\s\S]*?\*\/|(?<import>@import(?:\s|\/\*[\s\S]*?\*\/)+)(?:(?<importString>"(?:\\[\s\S]|[^"\\])*"|'(?:\\[\s\S]|[^'\\])*')|url\(\s*(?<importUrl>"(?:\\[\s\S]|[^"\\])*"|'(?:\\[\s\S]|[^'\\])*'|(?:\\[\s\S]|[^()'"\s\\])+)\s*\))|url\(\s*(?<asset>"(?:\\[\s\S]|[^"\\])*"|'(?:\\[\s\S]|[^'\\])*'|(?:\\[\s\S]|[^()'"\s\\])+)\s*\)|"(?:\\[\s\S]|[^"\\])*"|'(?:\\[\s\S]|[^'\\])*'/gi

function cssValue(value: string) {
  return (value.startsWith('"') || value.startsWith("'") ? value.slice(1, -1) : value).replace(
    /\\(?:([0-9a-f]{1,6})(?:\r\n|[ \n\r\t\f])?|(\r\n|[\n\r\f])|(.))/gi,
    (_original, escaped: string | undefined, _newline, literal: string | undefined) => {
      if (!escaped) return literal ?? ''
      const code = parseInt(escaped, 16)
      return code > 0 && code <= 0x10ffff && !(code >= 0xd800 && code <= 0xdfff) ? String.fromCodePoint(code) : '\ufffd'
    },
  )
}

export async function rewriteBookCss(text: string, replace: (value: string, imported: boolean) => Promise<string | undefined>) {
  const replacements = [...text.matchAll(cssTokens)].filter(({ groups }) =>
    groups?.import !== undefined || groups?.asset !== undefined)
  const values = await Promise.all(replacements.map(async ({ groups, 0: original }) => {
    const named = groups!
    const source = cssValue(named.importString ?? named.importUrl ?? named.asset)
    const value = await replace(source, named.import !== undefined)
    return value ? (named.import ?? '') + 'url(' + JSON.stringify(value) + ')' : original
  }))
  let cursor = 0
  let rewritten = ''
  replacements.forEach((match, i) => {
    rewritten += text.slice(cursor, match.index) + values[i]
    cursor = match.index + match[0].length
  })
  return rewritten + text.slice(cursor)
}

/** WebKit can omit the reader's SameSite session cookie in a blob frame.
 * Fetch local publication assets through the authenticated reader instead.
 * Keep links and location identifiers in the original publication namespace.
 */
export function webPublication(manifest: string, signal: AbortSignal) {
  const root = new URL('.', manifest)
  const urls = new Set<string>()
  const assets = new Map<string, Promise<string | undefined>>()
  const styles = new Map<string, string>()
  const local = (input: RequestInfo | URL, init?: RequestInit) =>
    fetch(input, { ...init, signal, credentials: 'same-origin', redirect: 'error' })

  function blobUrl(blob: Blob) {
    if (signal.aborted) return
    const result = URL.createObjectURL(blob)
    urls.add(result)
    return result
  }

  async function prepare(reference: string, source: string, css = false, chain: readonly string[] = []) {
    const url = bookAsset(reference, source, root)
    if (!url) return
    const fragment = url.hash
    url.hash = ''
    const key = url.href
    if (chain.includes(key)) return

    async function load() {
      const response = await local(key)
      if (!response.ok) return
      const mime = response.headers.get('Content-Type')?.split(';', 1)[0]
      if (mime === 'text/css' && css) {
        const updated = await rewriteBookCss(await response.text(), (value, imported) =>
          prepare(value, key, imported, [...chain, key]))
        return blobUrl(new Blob([updated], { type: 'text/css' }))
      }
      if (css || !mime || !/^(?:image\/[\w.+-]+|font\/[\w.+-]+|application\/(?:vnd\.ms-fontobject|vnd\.ms-opentype|font-woff|font-sfnt|x-font-ttf))$/.test(mime)) return
      if (mime === 'image/svg+xml') {
        // An opened SVG image gets an opaque origin rather than the reader's
        // origin, even if the source document contains active SVG content.
        return 'data:image/svg+xml,' + encodeURIComponent(await response.text())
      }
      return blobUrl(await response.blob())
    }

    let result: string | undefined
    if (css) {
      // Cache completed sheets only. Concurrent cyclic @import graphs must
      // not await each other's in-flight promise.
      result = styles.get(key) ?? await load().catch(() => undefined)
      if (result) styles.set(key, result)
    } else {
      if (!assets.has(key)) assets.set(key, load().catch(() => undefined))
      result = await assets.get(key)
    }
    return result ? result + fragment : undefined
  }

  async function materialize(doc: Document, source: string) {
    const imageReferences = [...doc.querySelectorAll('img[src], video[poster], image[*|href]')]
    const xlink = 'http://www.w3.org/1999/xlink'
    await Promise.all([
      ...[...doc.querySelectorAll('link[rel~="stylesheet"][href]')].map(async (el) => {
        const css = await prepare(el.getAttribute('href')!, source, true)
        if (css) el.setAttribute('href', css)
      }),
      ...imageReferences.map(async (el) => {
        const attribute = el.localName === 'img' ? 'src' : el.localName === 'video' ? 'poster' : 'href'
        const namespaced = attribute === 'href' && !el.hasAttribute('href')
        const reference = namespaced ? el.getAttributeNS(xlink, 'href') : el.getAttribute(attribute)
        const image = reference && await prepare(reference, source)
        if (image) {
          if (namespaced) el.setAttributeNS(xlink, 'xlink:href', image)
          else el.setAttribute(attribute, image)
        }
      }),
      ...[...doc.querySelectorAll('style, [style]')].map(async (el) => {
        const inline = el.localName === 'style'
        const content = (inline ? el.textContent : el.getAttribute('style')) ?? ''
        const updated = await rewriteBookCss(content, (value, imported) => prepare(value, source, imported))
        if (updated !== content) {
          if (inline) el.textContent = updated
          else el.setAttribute('style', updated)
        }
      }),
    ])
  }

  // Pictures, styles and fonts are blobs by now; the book's folder is for what isn't
  // materialized, such as sound.
  function protectFrame(doc: Document) {
    const book = root.href
    const fonts = `${root.origin}/fonts/`
    restrictBookPage(doc, {
      base: book, style: `${book} ${fonts} blob:`, image: `${book} blob: data:`,
      font: `${book} ${fonts} ${root.origin}/api/fonts/ blob: data:`, media: `${book} blob:`,
    })
    return true
  }

  const fetcher = new class extends HttpFetcher {
    override get(link: Link) {
      const source = link.toURL(manifest)
      if (!source || !bookAsset(source, manifest, root)) return super.get(link)
      const href = source
      return new class extends HttpResource {
        override async readAsXML() {
          const doc = await super.readAsXML()
          removeActiveContent(doc)
          await materialize(doc, href)
          return doc
        }
      }(local, link, href)
    }

    override close() {
      for (const url of urls) URL.revokeObjectURL(url)
      urls.clear()
      styles.clear()
      assets.clear()
    }
  }(local, manifest)
  return { fetcher, protectFrame }
}
