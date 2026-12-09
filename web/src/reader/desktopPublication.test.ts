import { Link } from '@readium/shared'
import { describe, expect, it } from 'vitest'
import { desktopPublication } from './desktopPublication'

describe('desktop publication resource boundary', () => {
  it('accepts a resource under the active publication on both desktop origins', async () => {
    for (const origin of ['monterrey://localhost', 'http://monterrey.localhost']) {
      const { fetcher } = desktopPublication(`${origin}/api/books/current/pub/manifest.json`)
      const chapter = new Link({ href: 'OEBPS/chapter.xhtml' })
      expect(await fetcher.get(chapter).link()).toBe(chapter)
    }
  })

  it('rejects resources outside the active publication before requesting them', () => {
    const { fetcher } = desktopPublication('monterrey://localhost/api/books/current/pub/manifest.json')
    for (const href of [
      'monterrey://localhost/api/local',
      'monterrey://localhost/api/books/other/pub/chapter.xhtml',
      'https://reader-fixture.invalid/',
    ]) {
      expect(() => fetcher.get(new Link({ href }))).toThrow('outside this publication')
    }
  })
})
