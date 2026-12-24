// A note's text (B7.2): Markdown's line breaks, bold, italics, lists and links, and nothing else.
// The app's rules are the same (app/lib/data/note_text.dart); the cases are in design/note-text.json.

export type NoteRun = { text: string; bold?: true; italic?: true; link?: string }
export type NoteBlock = { kind: 'text' | 'bullets' | 'numbers'; start?: number; lines: NoteRun[][] }
export type NoteMark = 'bold' | 'italic' | 'list' | 'link'

type Style = Omit<NoteRun, 'text'>

const bullet = /^\s*[-*•]\s+(\S.*)$/
const number = /^\s*(\d{1,3})[.)]\s+(\S.*)$/
// An escape, bold and italics, bold, italics twice, a link, and an address by itself.
const marks = /\\([\\*_[\]])|\*\*\*(\S(?:.*?\S)?)\*\*\*|\*\*(\S(?:.*?\S)??)\*\*(?!\*(?!\*))|\*([^\s*](?:[^*]*[^\s*])?)\*|_([^\s_](?:[^_]*[^\s_])?)_|\[([^\]]+)\]\(((?:https?:\/\/|mailto:)[^\s()]+)\)|(https?:\/\/[^\s<>]+)/g
const letter = /[\p{L}\p{N}]/u

function runs(text: string, style: Style = {}): NoteRun[] {
  const out: NoteRun[] = []
  const add = (run: NoteRun) => {
    const last = out.at(-1)
    if (last && last.bold === run.bold && last.italic === run.italic && last.link === run.link) last.text += run.text
    else out.push(run)
  }
  let at = 0
  const plain = (end: number) => { if (end > at) add({ ...style, text: text.slice(at, end) }) }
  const scan = new RegExp(marks)
  for (let match = scan.exec(text); match; match = scan.exec(text)) {
    const [all, escaped, both, bold, starred, lined, label, target, address] = match
    const slanted = starred ?? lined
    // 2*3*4 and snake_case_name are what they look like.
    if (slanted !== undefined && (letter.test(text[match.index - 1] ?? '') || letter.test(text[match.index + all.length] ?? ''))) {
      scan.lastIndex = match.index + 1
      continue
    }
    plain(match.index)
    at = match.index + all.length
    if (escaped !== undefined) add({ ...style, text: escaped })
    else if (both !== undefined) runs(both, { ...style, bold: true, italic: true }).forEach(add)
    else if (bold !== undefined) runs(bold, { ...style, bold: true }).forEach(add)
    else if (slanted !== undefined) runs(slanted, { ...style, italic: true }).forEach(add)
    else if (label !== undefined) runs(label, { ...style, link: target }).forEach(add)
    else {
      const link = address.replace(/[.,;:!?)'"\]*_]+$/, '')
      add({ ...style, text: link, link: style.link ?? link })
      at = match.index + link.length
      scan.lastIndex = at
    }
  }
  plain(text.length)
  return out
}

export function noteBlocks(note: string): NoteBlock[] {
  const blocks: NoteBlock[] = []
  let open: NoteBlock | undefined
  for (const line of note.split(/\r\n?|\n/)) {
    if (!line.trim()) {
      open = undefined
      continue
    }
    const dot = bullet.exec(line), count = dot ? null : number.exec(line)
    const kind = dot ? 'bullets' : count ? 'numbers' : 'text'
    if (open?.kind !== kind) blocks.push(open = { kind, ...(count ? { start: Number(count[1]) } : {}), lines: [] })
    open.lines.push(runs(dot?.[1] ?? count?.[2] ?? line.trim()))
  }
  return blocks
}

/** What a button beside a note does to the words chosen in it: a mark is put on, or taken off again. */
export function markNote(text: string, start: number, end: number, mark: NoteMark) {
  if (mark === 'list') {
    const from = text.lastIndexOf('\n', start - 1) + 1
    const next = text.indexOf('\n', end)
    const to = next < 0 ? text.length : next
    const lines = text.slice(from, to).split('\n')
    const listed = lines.every((line) => line.startsWith('- '))
    const changed = lines.map((line) => listed ? line.slice(2) : '- ' + line).join('\n')
    return { text: text.slice(0, from) + changed + text.slice(to), start: from, end: from + changed.length }
  }
  while (start < end && /\s/.test(text[start])) start++
  while (end > start && /\s/.test(text[end - 1])) end--
  const words = text.slice(start, end)
  if (mark === 'link') {
    const link = `[${words}](https://)`
    const at = start + words.length + 3
    return { text: text.slice(0, start) + link + text.slice(end), start: at, end: at + 8 }
  }
  const sign = mark === 'bold' ? '**' : '*'
  const width = sign.length
  if (words && text.slice(start - width, start) === sign && text.slice(end, end + width) === sign) {
    return { text: text.slice(0, start - width) + words + text.slice(end + width), start: start - width, end: end - width }
  }
  return { text: text.slice(0, start) + sign + words + sign + text.slice(end), start: start + width, end: end + width }
}
