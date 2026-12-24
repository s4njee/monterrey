import { desktop, downloadFile, saveNotesMarkdown } from '../platform'
import { notesFileName, notesMarkdown, type MarkdownBook } from './notes'

/** Saves a book's notes as Markdown: asks where on the desktop, and downloads them in a browser. */
export async function exportNotes(book: MarkdownBook, colorNames: Record<string, string>) {
  const markdown = notesMarkdown(book, colorNames)
  if (desktop) return (await saveNotesMarkdown(book.title, markdown)).saved
  downloadFile(notesFileName(book, new Set()), new Blob([markdown], { type: 'text/markdown' }))
  return true
}
