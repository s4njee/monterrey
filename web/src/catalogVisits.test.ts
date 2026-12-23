import { beforeEach, expect, test } from 'vitest'
import { oftenOpened, opened } from './catalogVisits'

const values = new Map<string, string>()
beforeEach(() => {
  values.clear()
  Object.defineProperty(globalThis, 'localStorage', {
    configurable: true,
    value: { getItem: (k: string) => values.get(k) ?? null, setItem: (k: string, v: string) => values.set(k, v) },
  })
})

test('the shelves opened most are offered, unless the page has them', () => {
  const open = (href: string, times: number) => { for (let i = 0; i < times; i++) opened('a', { href, title: href }, i) }
  open('manga', 5)
  open('new', 3)
  open('once', 1)
  open('libraries', 9)
  expect(oftenOpened('a', ['libraries']).map((s) => s.href)).toEqual(['manga', 'new'])
  expect(oftenOpened('b', [])).toEqual([])
})

test('a damaged list starts again', () => {
  values.set('monterrey-catalog-shelves:a', '{')
  expect(oftenOpened('a', [])).toEqual([])
  opened('a', { href: 'x', title: 'X' })
  expect(values.get('monterrey-catalog-shelves:a')).toContain('"times":1')
})
