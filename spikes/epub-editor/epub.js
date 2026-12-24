// A ZIP reader and writer small enough for a prototype, and the checks an edited EPUB needs.
// It has no parts that aren't in every current browser and web view.

const u16 = (d, i) => d.getUint16(i, true), u32 = (d, i) => d.getUint32(i, true)
const text = new TextDecoder(), bytes = new TextEncoder()
const through = async (data, stream) => new Uint8Array(await new Response(new Blob([data]).stream().pipeThrough(stream)).arrayBuffer())

const crcTable = Array.from({ length: 256 }, (_, n) => { for (let k = 0; k < 8; k++) n = n & 1 ? 0xedb88320 ^ (n >>> 1) : n >>> 1; return n >>> 0 })
const crc = (data) => { let c = ~0; for (const b of data) c = crcTable[(c ^ b) & 255] ^ (c >>> 8); return ~c >>> 0 }

/** The files of an EPUB in their order: [{ name, data }]. */
export async function unzip(buffer) {
  const d = new DataView(buffer), files = []
  let end = d.byteLength - 22
  while (end >= 0 && u32(d, end) !== 0x06054b50) end--
  if (end < 0) throw new Error('This isn’t a ZIP file.')
  for (let i = 0, at = u32(d, end + 16); i < u16(d, end + 10); i++) {
    if (u32(d, at) !== 0x02014b50) throw new Error('The file’s directory is damaged.')
    const method = u16(d, at + 10), size = u32(d, at + 20), n = u16(d, at + 28), local = u32(d, at + 42)
    const name = text.decode(new Uint8Array(buffer, at + 46, n))
    const start = local + 30 + u16(d, local + 26) + u16(d, local + 28)
    const raw = new Uint8Array(buffer, start, size)
    if (method !== 0 && method !== 8) throw new Error(`${name} is compressed in a way that can’t be read.`)
    const data = method ? await through(raw, new DecompressionStream('deflate-raw')) : raw.slice()
    if (crc(data) !== u32(d, at + 16)) throw new Error(`${name} is damaged.`)
    if (!name.endsWith('/')) files.push({ name, data })
    at += 46 + n + u16(d, at + 30) + u16(d, at + 32)
  }
  return files
}

/** An EPUB of the files: `mimetype` first and not compressed, as the format asks. */
export async function zip(files) {
  const parts = [], directory = []
  let at = 0
  for (const { name, data } of [...files].sort((a, b) => (b.name === 'mimetype') - (a.name === 'mimetype'))) {
    const title = bytes.encode(name), stored = name === 'mimetype'
    const packed = stored ? data : await through(data, new CompressionStream('deflate-raw'))
    const common = [20, 0x800, stored ? 0 : 8, 0, 0x21]
    const head = new DataView(new ArrayBuffer(30)), entry = new DataView(new ArrayBuffer(46))
    head.setUint32(0, 0x04034b50, true)
    entry.setUint32(0, 0x02014b50, true)
    entry.setUint16(4, 20, true)
    for (const [view, start] of [[head, 4], [entry, 6]]) {
      common.forEach((v, i) => view.setUint16(start + i * 2, v, true))
      view.setUint32(start + 10, crc(data), true)
      view.setUint32(start + 14, packed.length, true)
      view.setUint32(start + 18, data.length, true)
      view.setUint16(start + 22, title.length, true)
    }
    entry.setUint32(42, at, true)
    parts.push(head, title, packed)
    directory.push(entry, title)
    at += 30 + title.length + packed.length
  }
  const size = directory.reduce((n, p) => n + p.byteLength, 0), end = new DataView(new ArrayBuffer(22))
  end.setUint32(0, 0x06054b50, true)
  end.setUint16(8, files.length, true)
  end.setUint16(10, files.length, true)
  end.setUint32(12, size, true)
  end.setUint32(16, at, true)
  return new Blob([...parts, ...directory, end], { type: 'application/epub+zip' })
}

export const isText = (name) => /\.(x?html?|css|opf|ncx|xml|svg|txt)$/i.test(name)
export const decode = (data) => text.decode(data)
export const encode = (value) => bytes.encode(value)

/** A link in `from` as a path in the book, with its fragment; undefined if it leads elsewhere. */
export function resolve(from, href) {
  if (/^[a-z][a-z0-9+.-]*:/i.test(href)) return undefined
  const url = new URL(href, `http://book/${from.split('/').map(encodeURIComponent).join('/')}`)
  return { path: decodeURIComponent(url.pathname.slice(1)), id: decodeURIComponent(url.hash.slice(1)) }
}

const markup = (name) => /\.(x?html?|opf|ncx|xml|svg)$/i.test(name)
function parse(name, source) {
  const kind = /\.x?html?$/i.test(name) ? 'application/xhtml+xml' : 'application/xml'
  // A web view has none of XHTML's own names for characters.
  const doc = new DOMParser().parseFromString(source.replace(/&nbsp;/g, '\u00a0'), kind)
  const failed = doc.querySelector('parsererror')
  return { doc, error: failed && failed.textContent.replace(/\s+/g, ' ').slice(0, 200) }
}

/** The package document and what it lists, or why it can't be read. */
export function readPackage(files) {
  const file = (name) => files.find((f) => f.name === name)
  const container = file('META-INF/container.xml')
  const path = container && parse('container.xml', decode(container.data)).doc.querySelector('rootfile')?.getAttribute('full-path')
  const opf = path && file(path)
  if (!opf) return { problem: 'The package document is missing.' }
  const { doc, error } = parse(path, decode(opf.data))
  if (error) return { path, problem: error }
  const all = (tag) => [...doc.getElementsByTagNameNS('*', tag)]
  const items = all('item').map((e) => ({ id: e.getAttribute('id'), type: e.getAttribute('media-type'), path: resolve(path, e.getAttribute('href') ?? '')?.path }))
  const spine = all('itemref').map((e) => items.find((i) => i.id === e.getAttribute('idref')) ?? { missing: e.getAttribute('idref') })
  return { path, items, spine, title: all('title')[0]?.textContent ?? '' }
}

/** What is wrong with the book. An `error` stops readers; a `warning` is worth a look. */
export function validate(files) {
  const found = [], say = (level, name, message) => found.push({ level, name, message })
  const names = new Set(files.map((f) => f.name))
  if (files.length !== names.size) say('error', '', 'Two files have the same name.')
  if (decode(files.find((f) => f.name === 'mimetype')?.data ?? new Uint8Array()).trim() !== 'application/epub+zip') say('error', 'mimetype', 'It must say application/epub+zip.')
  const book = readPackage(files)
  if (book.problem) say('error', book.path ?? '', book.problem)
  if (!book.items) return found
  if (!book.title.trim()) say('error', book.path, 'The book has no title.')
  if (!book.spine.length) say('error', book.path, 'No chapters are listed.')
  for (const item of book.spine.filter((i) => i.missing)) say('error', book.path, `The chapter “${item.missing}” isn’t in the list of files.`)
  for (const item of book.items) if (item.path && !names.has(item.path)) say('error', book.path, `${item.path} is listed, but isn’t there.`)
  const listed = new Set(book.items.map((i) => i.path)), ids = new Map(), links = []
  for (const { name, data } of files) {
    if (!markup(name) || name === 'META-INF/container.xml') continue
    const { doc, error } = parse(name, decode(data))
    if (error) { say('error', name, error); continue }
    const seen = new Set()
    for (const e of doc.querySelectorAll('[id]')) {
      if (seen.has(e.id)) say('error', name, `The id “${e.id}” is used twice.`)
      seen.add(e.id)
    }
    ids.set(name, seen)
    if (name === book.path) continue
    for (const e of doc.querySelectorAll('[href], [src]')) {
      const to = resolve(name, e.getAttribute('src') ?? e.getAttribute('href'))
      if (to) links.push({ name, to })
    }
    if (doc.querySelector('script')) say('warning', name, 'It has a script, which most readers don’t run.')
  }
  for (const { name, to } of links) {
    if (!names.has(to.path)) say('error', name, `It points to ${to.path}, which isn’t there.`)
    else if (to.id && ids.has(to.path) && !ids.get(to.path).has(to.id)) say('warning', name, `It points to “${to.id}” in ${to.path}, which isn’t there.`)
  }
  for (const name of names) if (name !== 'mimetype' && !name.startsWith('META-INF/') && name !== book.path && !listed.has(name)) say('warning', name, 'The book doesn’t list this file.')
  return found
}

/** Every version of the files since the book was opened. Files that didn't change are shared. */
export class History {
  constructor(files) { this.states = [{ files, name: '', at: 0 }]; this.now = 0 }
  get files() { return this.states[this.now].files }
  /** Typing in one file within a second is one step. */
  change(name, value, at = Date.now()) {
    const last = this.states[this.now], data = encode(value)
    const files = this.files.map((f) => (f.name === name ? { name, data } : f))
    const joined = this.now > 0 && last.name === name && at - last.at < 1000
    this.states.length = this.now + (joined ? 0 : 1)
    this.states.push({ files, name, at })
    this.now = this.states.length - 1
  }
  /** Goes back or forward a step, and says which file it was in. */
  move(by) {
    const to = this.now + by
    if (to < 0 || to >= this.states.length) return undefined
    const { name } = this.states[by < 0 ? this.now : to]
    this.now = to
    this.states[to].at = 0
    return name
  }
}

/** A chapter as one page with its own styles and pictures inside, and no scripts. */
export function preview(files, name) {
  const { doc, error } = parse(name, decode(files.find((f) => f.name === name).data))
  if (error) return `<p style="font:16px sans-serif">${error.replace(/</g, '&lt;')}</p>`
  const get = (from, href) => { const to = resolve(from, href); return to && files.find((f) => f.name === to.path) }
  const inline = (f) => {
    const type = /\.svg$/i.test(f.name) ? 'image/svg+xml' : /\.png$/i.test(f.name) ? 'image/png' : /\.(woff2?|ttf|otf)$/i.test(f.name) ? 'font/sfnt' : 'image/jpeg'
    let s = ''
    for (let i = 0; i < f.data.length; i += 0x8000) s += String.fromCharCode(...f.data.subarray(i, i + 0x8000))
    return `data:${type};base64,${btoa(s)}`
  }
  const css = (from, source) => source.replace(/url\(\s*(["']?)(.*?)\1\s*\)/g, (all, _, href) => { const f = get(from, href); return f ? `url("${inline(f)}")` : all })
  for (const e of doc.querySelectorAll('script, iframe, object, embed, base, meta[http-equiv]')) e.remove()
  for (const e of doc.querySelectorAll('link[rel~=stylesheet]')) {
    const f = get(name, e.getAttribute('href') ?? '')
    const style = doc.createElementNS('http://www.w3.org/1999/xhtml', 'style')
    style.textContent = f ? css(f.name, decode(f.data)) : ''
    e.replaceWith(style)
  }
  for (const e of doc.querySelectorAll('img, image')) {
    const at = e.hasAttribute('src') ? 'src' : e.hasAttribute('href') ? 'href' : 'xlink:href'
    const f = get(name, e.getAttribute(at) ?? '')
    if (f) e.setAttribute(at, inline(f))
  }
  return doc.documentElement.outerHTML
}
