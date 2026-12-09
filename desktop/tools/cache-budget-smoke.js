;(async () => {
  const mode = globalThis.monterreyCacheSmoke
  const assert = (pass, message) => { if (!pass) throw new Error(message) }
  const log = body => fetch('/api/local/dev-log', { method: 'POST', body })
  const quit = () => { void fetch('/api/local/perf/quit', { method: 'POST' }).catch(() => {}) }
  async function json(path, method = 'GET', body) {
    const response = await fetch(path, {
      method, ...(body === undefined ? {} : { headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body) }),
    })
    assert(response.ok, `${method} ${path} returned ${response.status}`)
    return response.json()
  }
  async function until(check, problem) {
    for (let i = 0; i < 80; i++) {
      const result = await check()
      if (result) return result
      await new Promise(resolve => setTimeout(resolve, 80))
    }
    throw new Error(problem)
  }

  try {
    const shelf = await until(async () => (await json('/api/local')).folders[0], 'the source folder did not register')
    const local = await json(`/api/books?folder=${shelf.id}`)
    const comic = local.items.find(book => book.format === 'cbz')
    const pdf = local.items.find(book => book.format === 'pdf')
    assert(comic && pdf, 'expected local CBR and PDF')
    const progress = `/api/books/${comic.id}/progress`
    if (mode === 'index') {
      await json(progress, 'PUT', { totalProgression: 0.55, locator: { href: 'Issue/pages/10.png' } })
      await log(`CACHE_INDEX ${comic.id} ${pdf.id}`)
    } else if (mode === 'trim') {
      const cover = await fetch('/api/books/cached/cover?size=sm')
      assert(cover.ok && await cover.text() === 'cached cover bytes', 'the newest offline server cover was not kept')
    } else if (mode === 'remove') {
      const endpoint = `/api/local/cbr/${comic.id}/1`
      await until(async () => {
        const status = await json(endpoint)
        assert(status.state !== 'failed', status.message)
        return status.state === 'ready'
      }, 'evicted CBR did not extract again')
      const image = await fetch(`/api/books/${comic.id}/pages/1`)
      assert(image.ok && image.headers.get('content-type') === 'image/png', 'could not read extracted CBR page')
      assert((await image.arrayBuffer()).byteLength > 100, 'the CBR page was empty')
      await json(`/api/local/folders?folder=${shelf.id}`, 'DELETE')
      assert((await json('/api/local')).books === 0, 'the local shelf was not removed')
      await json('/api/local/folders', 'POST', { path: shelf.path })
      assert((await json(progress)).totalProgression === 0.55, 'the bookmark was lost after removal and re-add')
      await json('/api/local/server/sign-out', 'POST')
    } else {
      throw new Error('unknown smoke mode')
    }
    await log(`CACHE_BUDGET_OK ${mode}`)
    quit()
  } catch (error) {
    await log(`CACHE_BUDGET_FAIL ${mode}: ${error.message || error}`)
    quit()
  }
})()
