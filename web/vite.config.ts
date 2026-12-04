import { cpSync, createReadStream, existsSync, statSync } from 'node:fs'
import { join, normalize, sep } from 'node:path'
import react from '@vitejs/plugin-react'
import { defineConfig, type Plugin } from 'vite'

// pdf.js loads these at run time from /pdfjs/: decoders for JPEG 2000 and JBIG2
// scans (wasm), character maps for CJK text (cmaps), the 14 standard fonts and
// colour profiles. The JavaScript sandbox (quickjs) is left out: PDF scripts don't run.
const pdfjsDir = join(import.meta.dirname, 'node_modules/pdfjs-dist')
const pdfjsAssets = ['wasm', 'cmaps', 'standard_fonts', 'iccs']
const keep = (path: string) => !/quickjs/i.test(path)

function pdfjsFiles(): Plugin {
  let outDir = 'dist'
  return {
    name: 'pdfjs-files',
    configResolved(config) { outDir = join(config.root, config.build.outDir) },
    configureServer(server) {
      server.middlewares.use('/pdfjs', (req, res, next) => {
        const path = normalize(decodeURIComponent((req.url ?? '').split('?')[0]))
        const file = join(pdfjsDir, path)
        if (!file.startsWith(pdfjsDir + sep) || !pdfjsAssets.includes(path.split(sep)[1]) || !keep(file) ||
          !existsSync(file) || !statSync(file).isFile()) return next()
        if (file.endsWith('.wasm')) res.setHeader('Content-Type', 'application/wasm')
        createReadStream(file).pipe(res)
      })
    },
    closeBundle() {
      for (const dir of pdfjsAssets) {
        cpSync(join(pdfjsDir, dir), join(outDir, 'pdfjs', dir), { recursive: true, filter: keep })
      }
    },
  }
}

// In development the Go server runs on :8080 (make server-dev); proxy API calls to it.
export default defineConfig({
  plugins: [react(), pdfjsFiles()],
  server: {
    proxy: {
      '/api': 'http://localhost:8080',
      '/healthz': 'http://localhost:8080',
      '/spike/pubs': 'http://localhost:8080',
    },
  },
})
