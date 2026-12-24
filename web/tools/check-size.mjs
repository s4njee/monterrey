// The script the library needs before it shows, compressed as the server sends it, may not grow
// past the budget (backlog B16.12). Run after a build: npm run size
import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { gzipSync } from 'node:zlib'

const budget = 150 // KB; the story allows 250

const dist = join(import.meta.dirname, '../dist')
const html = readFileSync(join(dist, 'index.html'), 'utf8')
const scripts = [...html.matchAll(/(?:src|href)="(\/assets\/[^"]+\.js)"/g)].map((m) => m[1])
if (!scripts.length) throw new Error('index.html names no scripts')
const sizes = scripts.map((name) => {
  const data = readFileSync(join(dist, name))
  return { name, raw: data.length, sent: gzipSync(data, { level: 5 }).length }
})
const total = (key) => sizes.reduce((n, s) => n + s[key], 0) / 1000
console.log(`The library's first scripts: ${total('sent').toFixed(1)} KB sent (${total('raw').toFixed(1)} KB unpacked), of ${budget} KB`)
if (total('sent') > budget) {
  for (const s of sizes.sort((a, b) => b.sent - a.sent).slice(0, 10)) console.error(`${(s.sent / 1000).toFixed(1).padStart(8)} KB  ${s.name}`)
  console.error('Load what the library doesn\'t need with import() where it is used (see src/App.tsx).')
  process.exit(1)
}
