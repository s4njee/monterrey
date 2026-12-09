import { cpSync, createReadStream, existsSync, statSync } from 'node:fs'
import { join, normalize, resolve, sep } from 'node:path'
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
    configResolved(config) { outDir = resolve(config.root, config.build.outDir) },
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
export default defineConfig(({ mode }) => ({
  plugins: [react(), pdfjsFiles()],
  build: {
    ...(mode === 'pdf-spike' ? { rollupOptions: { input: ['index.html', 'pdf-spike.html'] } } : {}),
    ...(process.env.MONTERREY_LICENSE_AUDIT === '1' ? { license: { fileName: '.vite/third-party.json' } } : {}),
  },
  // The macOS bundle also targets WKWebView versions that predate the newer PDF.js built-ins.
  resolve: mode === 'macos' ? {
    alias: [
      { find: /^pdfjs-dist$/, replacement: 'pdfjs-dist/legacy/build/pdf.mjs' },
      { find: /^pdfjs-dist\/build\/pdf\.worker\.min\.mjs(?=\?|$)/, replacement: 'pdfjs-dist/legacy/build/pdf.worker.min.mjs' },
    ],
  } : undefined,
  server: {
    proxy: {
      '/api': 'http://localhost:8080',
      '/healthz': 'http://localhost:8080',
      '/spike/pubs': 'http://localhost:8080',
    },
  },
}))
