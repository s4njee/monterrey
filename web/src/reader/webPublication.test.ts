import { describe, expect, it } from 'vitest'
import { bookAsset, rewriteBookCss } from './webPublication'

describe('authenticated web EPUB artwork and styles', () => {
  it('resolves sibling resources without opening another book or origin', () => {
    const root = new URL('http://books.test:8080/api/books/current/pub/')
    const chapter = new URL('Text/chapter.xhtml', root).href
    expect(bookAsset('../Images/a.svg#logo', chapter, root)?.href).toBe(root.href + 'Images/a.svg#logo')
    for (const reference of ['#local', '../../../other/pub/a.svg', root.href.slice(0, -1) + '-private/a.png',
      'https://books.test:8080/api/books/current/pub/remote.svg', 'http://sub.books.test:8080/a.png',
      'http://test@books.test:8080/api/books/current/pub/a.png', 'data:image/svg+xml,abc']) {
      expect(bookAsset(reference, chapter, root)).toBeUndefined()
    }
  })

  it('rewrites linked artwork, fonts and imports without changing CSS strings or descriptors', async () => {
    const seen: [string, boolean][] = []
    const css = String.raw`@import /* book */ "sibling\2e css" print; .art { background: url('../plate.svg#blue'); content: "skip url(no.png)"; } /* url(no.jpg) */ @font-face { src: url(font.woff2) format("woff2"); }`
    const result = await rewriteBookCss(css, async (url, imported) => {
      seen.push([url, imported])
      return url.includes('plate') ? undefined : 'blob:fixture/' + url
    })
    expect(seen).toEqual([['sibling.css', true], ['../plate.svg#blue', false], ['font.woff2', false]])
    expect(result).toBe('@import /* book */ url("blob:fixture/sibling.css") print; .art { background: url(\'../plate.svg#blue\'); content: "skip url(no.png)"; } /* url(no.jpg) */ @font-face { src: url("blob:fixture/font.woff2") format("woff2"); }')
  })
})
