/** What a book's own pages may not do, in the browser and on the desktop: run scripts, embed
 * other documents, or send anything. The two readers share these rules. */

const active = 'base, script, iframe, frame, object, embed, portal, meta[http-equiv]'

export function removeActiveContent(doc: Document) {
  for (const element of doc.querySelectorAll(active)) element.remove()
}

/** Adds the page's own policy. It has no script-src, so inline handlers and javascript:
 * links are refused as well as script elements. */
export function restrictBookPage(doc: Document, sources: {
  base: string, style: string, image: string, font: string, media: string,
}) {
  const meta = doc.createElementNS('http://www.w3.org/1999/xhtml', 'meta')
  meta.setAttribute('http-equiv', 'Content-Security-Policy')
  meta.setAttribute('data-monterrey', 'publication')
  meta.setAttribute('content', bookPagePolicy(sources))
  doc.head.prepend(meta)
}

export function bookPagePolicy({ base, style, image, font, media }: Parameters<typeof restrictBookPage>[1]) {
  return [
    "default-src 'none'", "connect-src 'none'", `base-uri ${base}`, "form-action 'none'",
    `style-src ${style} 'unsafe-inline'`, `img-src ${image}`, `font-src ${font}`, `media-src ${media}`,
  ].join('; ')
}
