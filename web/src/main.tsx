import { lazy, StrictMode, Suspense } from 'react'
import { createRoot } from 'react-dom/client'
import './index.css'
import App from './App.tsx'
import { loadParts } from './desktopParts'
import { desktop } from './platform'

// Spike route (S0.3.2): the Readium reader against the Go server's RWPM harness.
const Root = location.pathname.startsWith('/spike/reader') ? lazy(() => import('./reader/EpubReader.tsx')) : App

// After an update the server no longer has the scripts of the version that's open: get the new
// page, once.
addEventListener('vite:preloadError', (event) => {
  try {
    const last = Number(sessionStorage.getItem('monterrey.reloaded'))
    if (Date.now() - last < 60_000) return
    sessionStorage.setItem('monterrey.reloaded', String(Date.now()))
  } catch { return /* without storage it could go on for ever */ }
  event.preventDefault()
  location.reload()
})

function draw() {
  createRoot(document.getElementById('root')!).render(
    <StrictMode>
      <Suspense fallback={<p role="status">Opening reader…</p>}><Root /></Suspense>
    </StrictMode>,
  )
}

if (desktop) void loadParts().then(draw)
else draw()
