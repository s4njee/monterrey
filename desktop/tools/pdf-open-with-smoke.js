// The file manager, not this probe, launches and forwards the PDFs.
;(async () => {
  const sleep = ms => new Promise(resolve => setTimeout(resolve, ms))
  const log = body => fetch('/api/local/dev-log', { method: 'POST', body })
  try {
    for (const [phase, name] of [['cold', 'Field guide résumé.pdf'], ['running', 'Rotated scan Ω.pdf']]) {
      let loaded = false
      for (let attempt = 0; attempt < 180; attempt++) {
        const reader = /^\/read\/([\w-]+)$/.exec(location.pathname)
        const canvas = document.querySelector('[data-comic-page] canvas')
        if (reader && canvas?.width && canvas?.height) {
          const response = await fetch(`/api/books/${reader[1]}`)
          if (response.ok) {
            const detail = await response.json()
            loaded = detail.format === 'pdf' && !detail.pdfImport && detail.file.name === name
          }
        }
        if (loaded) break
        await sleep(90)
      }
      if (!loaded) throw new Error(`${phase} PDF wasn’t rendered: ${document.body?.innerText.slice(0, 220)}`)
      await log(`PDF_OPEN_WITH_OK ${phase}`)
    }
  } catch (error) {
    await log(`PDF_OPEN_WITH_FAIL ${error.message || error}`)
  } finally {
    void fetch('/api/local/perf/quit', { method: 'POST' }).catch(() => {})
  }
})()
