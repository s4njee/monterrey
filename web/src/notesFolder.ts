// Keeps every book's notes as Markdown in a folder, such as an Obsidian vault's (B7.4). The desktop
// writes the files (desktop/app/src/notes_folder.rs); what's in them is made here.
import { useEffect } from 'react'
import { api } from './api'
import { highlightNames } from './personal'
import { notesFolder, updateNotesFolder } from './platform'
import { notesFiles, type NotesBook } from './reader/notes'

export const notesChanged = 'monterrey:notes-changed'

export async function writeNotesFolder() {
  const [{ books }, names] = await Promise.all([api<{ books: NotesBook[] }>('GET', '/api/notes'), highlightNames()])
  await updateNotesFolder(notesFiles(books, names))
}

/** Writes them when a window opens, and after each change here or from another device. */
export function useNotesFolder() {
  useEffect(() => {
    let timer = window.setTimeout(write, 5000)
    let writing = Promise.resolve()
    function write() {
      writing = writing.then(async () => {
        if ((await notesFolder()).folder) await writeNotesFolder()
      }).catch((e) => console.warn('notes folder:', e))
    }
    const soon = () => { clearTimeout(timer); timer = window.setTimeout(write, 2000) }
    addEventListener(notesChanged, soon)
    addEventListener('monterrey:library-changed', soon)
    return () => {
      clearTimeout(timer)
      removeEventListener(notesChanged, soon)
      removeEventListener('monterrey:library-changed', soon)
    }
  }, [])
}
