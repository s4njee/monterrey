import { describe, expect, it } from 'vitest'
import { ApiError } from './api'
import { sendParts, type ServerUpload, type Transport, type UploadPhase } from './uploadParts'

const MB = 1 << 20

/** A server that keeps parts, and a connection that can fail in the ways `faults` say. */
function server(faults: ((offset: number, part: Blob) => 'drop' | 'half' | 'lostAnswer' | number | undefined) = () => undefined) {
  const got: Uint8Array[] = []
  let received = 0
  let finishes = 0
  const keep = async (part: Blob) => { got.push(new Uint8Array(await part.arrayBuffer())); received += part.size }
  const t: Transport = {
    async send(_id, offset, part, progress) {
      const fault = faults(offset, part)
      if (typeof fault === 'number') return { status: fault, data: {} }
      if (fault === 'drop') throw new ApiError(0, 'lost')
      if (offset !== received) return { status: 409, received, data: {} }
      if (fault === 'half') { await keep(part.slice(0, part.size / 2)); throw new ApiError(0, 'lost') }
      await keep(part)
      progress(part.size)
      if (fault === 'lostAnswer') throw new ApiError(0, 'lost')
      return { status: 200, received, data: {} }
    },
    status: async () => ({ id: 'u', filename: 'x', size: 0, received }),
    finish: async () => (++finishes < 2 ? {} : { id: 'book' }), // still adding, then done
    wait: async (_ms, signal) => { if (signal?.aborted) throw new DOMException('', 'AbortError') },
  }
  return { t, bytes: async () => new Uint8Array(await new Blob(got as BlobPart[]).arrayBuffer()) }
}

const data = new Uint8Array(3 * MB + 17).map((_, i) => (i * 7) % 251)
const file = new Blob([data])
const upload = (received = 0): ServerUpload => ({ id: 'u', filename: 'x', size: file.size, received, partSize: MB })

describe('sendParts', () => {
  it('sends every byte once, in order, through dropped and half-sent parts', async () => {
    let n = 0
    const s = server(() => (['drop', undefined, 'half', 'lostAnswer', 502] as const)[n++])
    const phases = new Set<UploadPhase>()
    let last = 0
    expect(await sendParts(upload(), file, (sent, phase) => { phases.add(phase); last = sent }, undefined, s.t)).toBe('book')
    expect(await s.bytes()).toEqual(data)
    expect([...phases].sort()).toEqual(['adding', 'sending', 'waiting'])
    expect(last).toBe(file.size)
  })
  it("sends smaller parts when a proxy's limit refuses them", async () => {
    const s = server((_o, part) => (part.size > 600 * 1024 ? 413 : undefined))
    expect(await sendParts(upload(), file, () => {}, undefined, s.t)).toBe('book')
    expect(await s.bytes()).toEqual(data)
  })
  it('stops on an answer that will not change', async () => {
    await expect(sendParts(upload(), file, () => {}, undefined, server(() => 507).t)).rejects.toMatchObject({ status: 507 })
    await expect(sendParts(upload(), file, () => {}, undefined, server(() => 413).t)).rejects.toMatchObject({ status: 413 })
  })
  it('can be cancelled while it waits', async () => {
    const stop = new AbortController()
    const sent = sendParts(upload(), file, (_s, phase) => { if (phase === 'waiting') stop.abort() }, stop.signal, server(() => 'drop').t)
    await expect(sent).rejects.toMatchObject({ name: 'AbortError' })
  })
})
