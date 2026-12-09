// Inject with MONTERREY_DEV_SCRIPT in an isolated desktop probe. Open a CBZ
// with at least three supported pages. Test the download with a clean profile,
// or use a fresh cache and preinstalled weights in a network namespace with
// mangaUpscaleOffline set to true.
;(async () => {
  const requests = []
  const fetchNative = window.fetch.bind(window)
  const currentPage = () => Number(document.querySelector('input[aria-label="Go to page"]')?.value)
  window.fetch = (input, options) => {
    if (input === '/api/local/upscale/page' && options?.method === 'POST') {
      const { page } = JSON.parse(options.body)
      const original = document.querySelector(`[data-comic-page="${page + 1}"] [data-comic-original]`)
      requests.push({ page, viewing: currentPage() - 1, paintedOriginal: !!(original?.complete && original.naturalWidth) })
    }
    return fetchNative(input, options)
  }
  const log = (body) => fetchNative('/api/local/dev-log', { method: 'POST', body })
  const viewport = () => document.querySelector('[aria-label="Comic pages"]')
  const button = (label, root = document) => [...root.querySelectorAll('button')]
    .find(item => item.textContent.trim() === label)
  const Aa = () => document.querySelector('[aria-label="Reading settings"]')
  const toggle = () => document.querySelector('[data-setting="ai-upscale"]')
  const enabled = () => toggle()?.getAttribute('aria-checked') === 'true'
  const dialog = () => [...document.querySelectorAll('dialog[open]')]
    .find(item => item.querySelector('h2')?.textContent === 'Download Waifu2x weights')
  const choose = (element, value) => {
    element.value = value
    element.dispatchEvent(new Event('change', { bubbles: true }))
  }
  async function until(read, message, attempts = 160) {
    for (let i = 0; i < attempts; i++) {
      const result = await read()
      if (result) return result
      await new Promise(resolve => setTimeout(resolve, 100))
    }
    const alerts = [...document.querySelectorAll('[role="alert"], [role="status"]')]
      .filter(element => !element.hidden).map(element => element.textContent.trim()).filter(Boolean).join(' | ')
    throw new Error(message + (alerts ? ' / ' + alerts : ''))
  }
  try {
    await until(() => viewport()?.querySelector('[data-comic-original]')?.naturalWidth && Aa(), 'Comic did not open')
    const openSettings = async () => {
      if (Aa().getAttribute('aria-expanded') !== 'true') Aa().click()
      return until(toggle, 'Aa did not offer AI Upscale')
    }
    const closeSettings = () => {
      const panel = toggle()?.closest('dialog')
      if (panel) panel.querySelector('[aria-label="Close dialog"]').click()
      else if (toggle()) Aa().click()
    }
    const upscale = await openSettings()
    const settingsSelect = values => [...document.querySelectorAll('select')]
      .find(input => values.every(value => [...input.options].some(item => item.value === value)))
    choose(await until(() => settingsSelect(['single', 'spread', 'scroll']), 'Comic layout was missing'), 'single')
    choose(await until(() => settingsSelect(['book', 'rtl', 'ltr']), 'Reading direction was missing'), 'rtl')
    await until(() => viewport().dataset.direction === 'rtl' && viewport().dataset.layout === 'single', 'RTL single-page mode was not applied')
    if (enabled() || requests.length) throw new Error('Original is not the default in a fresh profile')
    const expected = currentPage() - 1
    if (globalThis.mangaUpscaleOffline) {
      const model = await (await fetchNative('/api/local/upscale')).json()
      if (!model.installed) throw new Error('Offline test needs preinstalled weights')
      upscale.click()
    } else {
      const download = await until(() => button('Download Waifu2x weights'), 'Aa had no model download button')
      download.click()
      const confirm = await until(() => dialog() && button('Download and enable', dialog()), 'No explicit download confirmation')
      if (!dialog().textContent.includes('Download size') || requests.length) throw new Error('Consent or download size was missing')
      await log('MANGA_UPSCALE_DOWNLOAD_CONFIRMED')
      confirm.click()
    }
    await until(() => !dialog() && enabled(), 'Could not enable Waifu2x', 1250)
    const enhanced = page => {
      const image = viewport().querySelector(`[data-comic-page="${page + 1}"] [data-comic-upscaled]`)
      return image?.naturalWidth ? image : null
    }
    const id = location.pathname.split('/').at(-1)
    const manifest = await (await fetchNative('/api/books/' + id + '/pages')).json()
    function verifyDimensions(image, page) {
      const { width, height } = manifest.pages[page]
      if (image.naturalWidth !== 2 * width || image.naturalHeight !== 2 * height)
        throw new Error(`Incorrect dimensions: ${width}×${height} -> ${image.naturalWidth}×${image.naturalHeight}`)
    }
    verifyDimensions(await until(() => enhanced(expected), 'No enhanced current page appeared', 1250), expected)
    const nextReadyText = `Page ${expected + 2} is ready.`
    await until(() => [...document.querySelectorAll('[role="status"]')]
      .some(element => element.textContent.includes(nextReadyText)), 'The next page was not prepared in the background', 1250)
    if (requests.length !== 2 || !requests[0].paintedOriginal || requests[0].page !== expected ||
      requests[1].page !== expected + 1 || requests[1].viewing !== expected)
      throw new Error('Did not process the current page followed by exactly one unseen page')
    if (currentPage() !== expected + 1) throw new Error('Prefetch moved the reader')
    closeSettings()
    await until(() => !toggle(), 'Aa did not close')
    viewport().dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowLeft', bubbles: true }))
    await until(() => currentPage() === expected + 2, 'Left Arrow did not advance in RTL')
    const next = await until(() => enhanced(expected + 1), 'The prefetched page did not display')
    verifyDimensions(next, expected + 1)
    if (requests.filter(req => req.page === expected + 1).length !== 1) throw new Error('The page turn repeated a completed upscale')
    ;(await openSettings()).click()
    await until(() => !enabled() && !viewport().querySelector('[data-comic-upscaled]') &&
      viewport().querySelector('[data-comic-original]')?.naturalWidth, 'Turning the switch off did not restore the original')
    await log(`MANGA_UPSCALE_PASS ${globalThis.mangaUpscaleOffline ? 'offline' : 'online'} RTL page=${expected + 2} ${next.naturalWidth}x${next.naturalHeight} no duplicate`)
  } catch (error) {
    await log('MANGA_UPSCALE_FAIL ' + error.message)
  } finally {
    void fetchNative('/api/local/perf/quit', { method: 'POST' }).catch(() => {})
  }
})()
