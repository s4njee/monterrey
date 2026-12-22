import { HttpFetcher, HttpResource, type Link } from '@readium/shared'

function inPublication(url: URL, root: URL) {
  return url.protocol === root.protocol && url.host === root.host &&
    !url.username && !url.password && url.pathname.startsWith(root.pathname)
}

function stripNavigation(doc: Document, source: string, root: URL) {
  for (const element of doc.querySelectorAll('base, script, iframe, frame, object, embed, portal, meta[http-equiv]')) {
    element.remove()
  }
  for (const link of doc.querySelectorAll('link')) {
    if (link.getAttribute('rel')?.toLowerCase() !== 'stylesheet') link.remove()
  }
  for (const link of doc.querySelectorAll('a, area')) {
    link.removeAttribute('target')
    link.removeAttribute('ping')
    link.removeAttributeNS('http://www.w3.org/1999/xlink', 'href')
    const href = link.getAttribute('href')
    if (!href) continue
    try {
      if (inPublication(new URL(href, source), root)) continue
    } catch {
      // Links with invalid URLs are inert too.
    }
    link.removeAttribute('href')
  }
}

export function desktopPublication(manifestUrl: string) {
  const root = new URL('.', manifestUrl)
  // URL.origin may report "null" for a custom scheme even in a local WebKit webview.
  const origin = `${root.protocol}//${root.host}`
  const book = root.href
  const fetchLocal = (input: RequestInfo | URL, init?: RequestInit) => {
    const url = new URL(input instanceof Request ? input.url : input, manifestUrl)
    if (!inPublication(url, root)) throw new Error('The resource is outside this publication.')
    return fetch(url, { ...init, redirect: 'error' })
  }

  class PublicationResource extends HttpResource {
    private readonly source: string

    constructor(link: Link, source: string) {
      super(fetchLocal, link, source)
      this.source = source
    }

    override async readAsXML() {
      const doc = await super.readAsXML()
      stripNavigation(doc, this.source, root)
      return doc
    }
  }

  const fetcher = new class extends HttpFetcher {
    override get(link: Link) {
      const source = link.toURL(manifestUrl)
      if (!source || !inPublication(new URL(source, manifestUrl), root)) {
        throw new Error('The resource is outside this publication.')
      }
      return new PublicationResource(link, source)
    }
  }(fetchLocal, manifestUrl)

  // Readium builds a fresh blob document, so the resource's response CSP does
  // not travel with it. The trusted navigator can still operate on the DOM.
  function protectFrame(doc: Document) {
    const meta = doc.createElementNS('http://www.w3.org/1999/xhtml', 'meta')
    meta.setAttribute('http-equiv', 'Content-Security-Policy')
    meta.setAttribute('data-monterrey', 'publication')
    meta.setAttribute('content', [
      "default-src 'none'", "connect-src 'none'", `base-uri ${book}`, "form-action 'none'",
      `style-src ${book} ${origin}/fonts/reader-fonts.css ${origin}/fonts/reader-pages.css blob: 'unsafe-inline'`,
      `img-src ${book} data:`, `font-src ${book} ${origin}/fonts/ data:`, `media-src ${book}`,
    ].join('; '))
    doc.head.prepend(meta)
    return true
  }

  return { fetcher, protectFrame, fonts: `${origin}/fonts/` }
}
