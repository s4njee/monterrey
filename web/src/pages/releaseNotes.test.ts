import { expect, it } from 'vitest'
import { releaseNotes } from './releaseNotes'

it('splits release notes into headings, lists and paragraphs', () => {
  expect(releaseNotes(`## Breaking changes

- **Old apps.** Update the app to 1.2.0
  or later ([why](https://example.org/x)).
- Second.

## New

One line
and another with \`code\`.

<b>Not markup</b>`)).toEqual([
    { kind: 'heading', text: 'Breaking changes' },
    { kind: 'list', items: ['Old apps. Update the app to 1.2.0 or later (why).', 'Second.'] },
    { kind: 'heading', text: 'New' },
    { kind: 'text', text: 'One line and another with code.' },
    { kind: 'text', text: '<b>Not markup</b>' },
  ])
  expect(releaseNotes('')).toEqual([])
})
