// A zip of text files, uncompressed: enough for notes, without a library for it.
const table = Uint32Array.from({ length: 256 }, (_, n) => {
  for (let bit = 0; bit < 8; bit++) n = n & 1 ? 0xedb88320 ^ (n >>> 1) : n >>> 1
  return n
})

export function crc32(bytes: Uint8Array) {
  let crc = 0xffffffff
  for (const byte of bytes) crc = table[(crc ^ byte) & 0xff] ^ (crc >>> 8)
  return (crc ^ 0xffffffff) >>> 0
}

export type TextFile = { name: string; text: string }

export function zipFiles(files: readonly TextFile[], when = new Date()): Uint8Array<ArrayBuffer> {
  const encoder = new TextEncoder()
  const time = when.getHours() << 11 | when.getMinutes() << 5 | when.getSeconds() >> 1
  const date = Math.max(0, when.getFullYear() - 1980) << 9 | (when.getMonth() + 1) << 5 | when.getDate()
  const entries = files.map((file) => {
    const name = encoder.encode(file.name), data = encoder.encode(file.text)
    // What the file's own header and the list at the end both say of it. 0x800: the name is UTF-8.
    const about = [[2, 20], [2, 0x800], [2, 0], [2, time], [2, date], [4, crc32(data)], [4, data.length], [4, data.length],
      [2, name.length], [2, 0]]
    return { name, data, about }
  })
  const size = entries.reduce((sum, { name, data }) => sum + 76 + 2 * name.length + data.length, 22)
  const out = new Uint8Array(size)
  const view = new DataView(out.buffer)
  let at = 0
  const numbers = (list: number[][]) => {
    for (const [width, value] of list) {
      if (width === 2) view.setUint16(at, value, true)
      else view.setUint32(at, value, true)
      at += width
    }
  }
  const bytes = (data: Uint8Array) => { out.set(data, at); at += data.length }
  const starts = entries.map(({ name, data, about }) => {
    const start = at
    numbers([[4, 0x04034b50], ...about])
    bytes(name)
    bytes(data)
    return start
  })
  const list = at
  entries.forEach(({ name, about }, i) => {
    numbers([[4, 0x02014b50], [2, 20], ...about, [2, 0], [2, 0], [2, 0], [4, 0], [4, starts[i]]])
    bytes(name)
  })
  numbers([[4, 0x06054b50], [2, 0], [2, 0], [2, entries.length], [2, entries.length], [4, at - list], [4, list], [2, 0]])
  return out
}
