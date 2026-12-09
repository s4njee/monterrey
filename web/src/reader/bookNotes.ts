import type { ReadingLocator } from '../api'
import type { QuoteInput } from './quotes'

export type NoteTarget = ({ kind: 'text' } & QuoteInput) | { kind: 'page'; page: number; locator?: ReadingLocator }
export type BookNote = { id: string; body: string; target: NoteTarget; createdAt: number; updatedAt: number }

export function notePage(target: NoteTarget) {
  return target.kind === 'page' ? target.page : target.anchor.format === 'pdf'
    ? target.anchor.page : target.anchor.locator.locations?.position
}

export function bookNotesMarkdown(title: string, notes: readonly BookNote[]) {
  const records = notes.map(({ body, target }) => {
    const page = notePage(target)
    const excerpt = target.kind === 'text' ? target.text.split(/\r?\n/).map((line) => '> ' + line).join('\n') + '\n\n' : ''
    return `## ${page ? 'Page ' + page : 'Selected passage'}\n\n${excerpt}${body.trim()}\n`
  })
  return `# Notes — ${title.replace(/\s+/g, ' ').trim()}\n\n${records.join('\n')}`
}
