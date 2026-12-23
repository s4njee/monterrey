import { execFileSync } from 'node:child_process'
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { expect, it } from 'vitest'
import { crc32, zipFiles } from './zip'

it('sums bytes as zip does', () => {
  expect(crc32(new TextEncoder().encode('123456789'))).toBe(0xcbf43926)
})

it('writes a zip other programs open', () => {
  const files = [{ name: 'Café.md', text: '# Café\n\n> été 🧭\n' }, { name: 'Empty.md', text: '' }]
  const zip = zipFiles(files, new Date(2026, 11, 23, 9, 30, 10))
  expect([...zip.slice(0, 4)]).toEqual([0x50, 0x4b, 3, 4])
  const dir = mkdtempSync(join(tmpdir(), 'cafe-zip-'))
  try {
    writeFileSync(join(dir, 'notes.zip'), zip)
    try { execFileSync('python3', ['-m', 'zipfile', '-e', 'notes.zip', '.'], { cwd: dir, stdio: 'pipe' }) }
    catch (error) {
      if ((error as NodeJS.ErrnoException).code === 'ENOENT') return // no Python here to check with
      throw error
    }
    for (const { name, text } of files) expect(readFileSync(join(dir, name), 'utf8')).toBe(text)
  } finally { rmSync(dir, { recursive: true }) }
})
