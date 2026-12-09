// Run the installed typography-probe build without touching the live profile.
import { spawn } from 'node:child_process'
import { closeSync, openSync } from 'node:fs'
import { mkdtemp, readFile, realpath, writeFile } from 'node:fs/promises'
import { tmpdir, platform, release } from 'node:os'
import { join } from 'node:path'
import { setTimeout as delay } from 'node:timers/promises'
import { fileURLToPath } from 'node:url'

const input = process.argv[2]
const manual = process.argv[3] === '--keyboard'
if (!input || process.argv.length !== (manual ? 4 : 3)) {
  console.error('Usage: node desktop/tools/typography-platform-smoke.mjs <probe executable|probe .app> [--keyboard]')
  process.exit(2)
}

const path = await realpath(input)
const executable = path.endsWith('.app') ? join(path, 'Contents', 'MacOS', 'monterrey') : path
const fixtures = ['typography.epub', 'fixed-layout.epub', 'field-guide.pdf', 'rotated-scan.pdf', 'nested.cbz']
  .map((name) => fileURLToPath(new URL('../core/tests/fixtures/' + name, import.meta.url)))
const font = fileURLToPath(new URL('../../web/public/fonts/Newsreader.ttf', import.meta.url))
const script = await readFile(new URL('./typography-smoke.js', import.meta.url), 'utf8')
const scratch = await mkdtemp(join(tmpdir(), 'monterrey-typography-'))
const log = join(scratch, 'probe.log')
const report = { platform: platform(), release: release(), phases: [] }
let child

console.log('Typography smoke profile: ' + scratch)
process.on('SIGINT', () => { child?.kill(); process.exitCode = 130 })

async function readLog() {
  return readFile(log, 'utf8').catch((error) => {
    if (error.code === 'ENOENT') return ''
    throw error
  })
}

function launch(args, extraEnv, filename) {
  const output = openSync(join(scratch, filename), 'w')
  try {
    return spawn(executable, args, {
      env: { ...process.env, MONTERREY_TYPOGRAPHY_TEST_ROOT: scratch, ...extraEnv },
      stdio: ['ignore', output, output],
    })
  } finally { closeSync(output) }
}

async function run(restart) {
  const phase = restart ? 'restart' : 'interactive'
  const probe = join(scratch, phase + '.js')
  await writeFile(probe, 'globalThis.typographyNativeProbe = true;\n' +
    (restart ? 'globalThis.typographyReopen = true;\n' : '') + script)
  const offset = (await readLog()).length
  child = launch(restart ? [] : fixtures, { MONTERREY_DEV_SCRIPT: probe }, phase + '.log')
  let startError
  child.on('error', (error) => { startError = error })
  let announced = false
  let result
  const deadline = Date.now() + 240_000
  while (Date.now() < deadline) {
    if (startError) throw startError
    const lines = (await readLog()).slice(offset)
    if (!announced && lines.includes('EPIC4_PICK_FONT')) {
      console.log('Choose the bundled test font in the app’s native file picker:\n' + font)
      announced = true
    }
    if (lines.includes('EPIC4_FAIL')) throw new Error(lines.slice(lines.indexOf('EPIC4_FAIL')).trim())
    if (lines.includes('EPIC4_PASS ' + phase)) result = lines.trim()
    if (child.exitCode !== null || child.signalCode !== null) {
      if (child.exitCode !== 0 || !result) {
        const processLog = await readFile(join(scratch, phase + '.log'), 'utf8')
        throw new Error(phase + ' probe exited without passing: ' + processLog.trim().slice(-2000))
      }
      report.phases.push(phase)
      console.log(result)
      child = undefined
      return
    }
    await delay(150)
  }
  throw new Error('Timed out during ' + phase + '. Check ' + log)
}

try {
  if (manual) {
    console.log('Manual keyboard session. Open Narrator or VoiceOver and use the typography QA checklist. Quit when done.')
    child = launch(fixtures, { MONTERREY_DEV_SCRIPT: '' }, 'keyboard.log')
    await new Promise((resolve, reject) => {
      child.once('error', reject)
      child.once('exit', (code) => {
        if (code === 0) resolve()
        else reject(new Error('Keyboard probe exited unexpectedly. See ' + join(scratch, 'keyboard.log')))
      })
    })
  } else {
    await run(false)
    await run(true)
    await writeFile(join(scratch, 'results.json'), JSON.stringify(report, null, 2) + '\n')
    console.log('Typography smoke passed, including restart. Results: ' + join(scratch, 'results.json'))
  }
} catch (error) {
  console.error(error.message)
  child?.kill()
  process.exitCode ||= 1
}
