import { expect, it, vi } from 'vitest'
import { MangaUpscaleQueue, type UpscaleSnapshot } from './mangaUpscaleQueue'

function harness() {
  const loads: { id: string; page: number; signal: AbortSignal; finish: () => void; fail: () => void }[] = []
  const release = vi.fn()
  let view: UpscaleSnapshot
  const queue = new MangaUpscaleQueue((id, page, signal) => new Promise((resolve, reject) =>
    loads.push({ id, page, signal, finish: () => resolve(`${id}/${page}`), fail: () => reject(new Error('failed')) }),
  ), release, snapshot => { view = snapshot })
  return { queue, loads, release, read: (page: number) => view.pages.get(page) }
}

it('waits for the original and then starts exactly one next page', async () => {
  const { queue, loads, read, release } = harness()
  queue.target('manga', 1, 3)
  expect(loads).toHaveLength(0)
  queue.originalPainted('manga', 1)
  expect(loads.map(work => work.page)).toEqual([1])
  await loads[0].finish()
  expect(loads.map(work => work.page)).toEqual([1, 3])
  await loads[1].finish()
  expect(read(3)).toEqual({ state: 'ready', url: 'manga/3' })
  expect(loads).toHaveLength(2)
  queue.target('manga', 3, 5)
  expect(read(3)).toEqual({ state: 'ready', url: 'manga/3' })
  expect(loads.map(work => work.page)).toEqual([1, 3, 5])
  expect(release).toHaveBeenCalledWith('manga/1')
})

it('adopts a pending prefetch without cancelling or starting a duplicate', async () => {
  const { queue, loads, read } = harness()
  queue.target('manga', 0, 1)
  queue.originalPainted('manga', 0)
  await loads[0].finish()
  queue.target('manga', 1, 2)
  queue.originalPainted('manga', 1)
  expect(loads).toHaveLength(2)
  expect(loads[1].signal.aborted).toBe(false)
  await loads[1].finish()
  expect(read(1)).toEqual({ state: 'ready', url: 'manga/1' })
  expect(loads[2].page).toBe(2)
})

it('cancels speculative work on a backwards jump or switch off', async () => {
  const { queue, loads, read, release } = harness()
  queue.target('manga', 1, 2)
  queue.originalPainted('manga', 1)
  await loads[0].finish()
  queue.target('manga', 0, 1)
  expect(loads[1].signal.aborted).toBe(true)
  expect(read(1)?.state).toBe('ready')
  queue.originalPainted('manga', 0)
  expect(loads[2].page).toBe(0)
  queue.clear()
  expect(loads[2].signal.aborted).toBe(true)
  await loads[1].finish() // A late response must never repopulate the reader.
  expect(read(2)).toBeUndefined()
  expect(release).toHaveBeenCalledWith('manga/2')
  expect(release).toHaveBeenCalledWith('manga/1')
})

it('retries a failed prefetch as foreground when the original is visible', async () => {
  const { queue, loads, read } = harness()
  queue.target('manga', 0, 1)
  queue.originalPainted('manga', 0)
  await loads[0].finish()
  queue.target('manga', 1, 2)
  queue.originalPainted('manga', 1)
  loads[1].fail()
  await Promise.resolve()
  await Promise.resolve()
  expect(loads.map(work => work.page)).toEqual([0, 1, 1])
  await loads[2].finish()
  expect(read(1)?.state).toBe('ready')
})
