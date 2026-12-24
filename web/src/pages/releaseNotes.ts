export type NoteBlock = { kind: 'heading' | 'text'; text: string } | { kind: 'list'; items: string[] }

/** The words of inline Markdown: links, code and emphasis without their marks. */
const plain = (s: string) => s.replace(/!?\[([^\]]*)\]\([^)\s]*\)/g, '$1').replace(/\*\*(.+?)\*\*/g, '$1').replace(/`([^`]+)`/g, '$1').trim()

/** Splits a release's Markdown notes into headings, lists and paragraphs, which is all they use (B1.8). */
export function releaseNotes(markdown: string): NoteBlock[] {
  const blocks: NoteBlock[] = []
  let open = false // whether the next line goes on with the last block
  for (const line of markdown.split('\n')) {
    const text = line.trim()
    const last = blocks[blocks.length - 1]
    const heading = /^#{1,6}\s+(.*)$/.exec(text)
    const item = /^[-*]\s+(.*)$/.exec(text)
    if (!text) {
      open = false
      continue
    }
    if (heading) {
      blocks.push({ kind: 'heading', text: heading[1] })
      open = false
      continue
    }
    if (item) {
      if (last?.kind === 'list') last.items.push(item[1])
      else blocks.push({ kind: 'list', items: [item[1]] })
    } else if (open && last?.kind === 'list') last.items[last.items.length - 1] += ` ${text}`
    else if (open && last?.kind === 'text') last.text += ` ${text}`
    else blocks.push({ kind: 'text', text })
    open = true
  }
  return blocks.map((b) => (b.kind === 'list' ? { ...b, items: b.items.map(plain) } : { ...b, text: plain(b.text) }))
}
