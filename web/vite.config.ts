import { createHash } from 'node:crypto'
import { cpSync, createReadStream, existsSync, readdirSync, readFileSync, rmSync, statSync } from 'node:fs'
import { join, normalize, relative, resolve, sep } from 'node:path'
import react from '@vitejs/plugin-react'
import { build, defineConfig, type Plugin } from 'vite'

// pdf.js loads these at run time from /pdfjs/: decoders for JPEG 2000 and JBIG2
// scans (wasm), character maps for CJK text (cmaps), the 14 standard fonts and
// colour profiles. The JavaScript sandbox (quickjs) is left out: PDF scripts don't run.
const pdfjsDir = join(import.meta.dirname, 'node_modules/pdfjs-dist')
const pdfjsAssets = ['wasm', 'cmaps', 'standard_fonts', 'iccs']
const keep = (path: string) => !/quickjs/i.test(path)

// Monterrey Desktop has a size limit and carries a copy of all this, so its builds leave out what
// only a browser asks for: installing the page, the service worker, and the decoders for
// browsers without WebAssembly, which the web views it runs in all have.
const desktopModes = ['desktop', 'macos']
const browserOnly = ['apple-touch-icon.png', 'icon-192.png', 'icon-512.png', 'manifest.webmanifest',
  'pdfjs/wasm/jbig2_nowasm_fallback.js', 'pdfjs/wasm/openjpeg_nowasm_fallback.js']

function withoutBrowserFiles(): Plugin {
  let outDir = 'dist'
  return {
    name: 'without-browser-files',
    apply: 'build',
    configResolved(config) { outDir = resolve(config.root, config.build.outDir) },
    closeBundle: { order: 'post', sequential: true, handler() { for (const file of browserOnly) rmSync(join(outDir, file)) } },
  }
}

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

// The service worker that opens Cafe without the server (src/offline/sw.ts), built last because
// it lists every file of the build. A new build gives it a new name, so browsers fetch it again.
function serviceWorker(): Plugin {
  let outDir = 'dist'
  return {
    name: 'service-worker',
    apply: 'build',
    configResolved(config) { outDir = resolve(config.root, config.build.outDir) },
    closeBundle: {
      order: 'post',
      sequential: true,
      async handler() {
        const files = readdirSync(outDir, { recursive: true, withFileTypes: true })
          .filter((entry) => entry.isFile() && !entry.name.startsWith('.') && !/^(sw\.js|index\.html|pdf-spike\.html)$|OFL\.txt$/.test(entry.name))
          .map((entry) => relative(outDir, join(entry.parentPath, entry.name)).split(sep).join('/'))
          .filter((path) => !path.includes('licenses/') && !path.startsWith('.'))
          .sort()
        const sum = createHash('sha256')
        for (const file of ['index.html', ...files]) sum.update(file).update(readFileSync(join(outDir, file)))
        await build({
          configFile: false,
          publicDir: false,
          logLevel: 'warn',
          define: {
            appFiles: JSON.stringify(['/', ...files.map((file) => `/${file}`)]),
            appVersion: JSON.stringify(sum.digest('hex').slice(0, 12)),
          },
          build: {
            outDir, emptyOutDir: false,
            lib: { entry: join(import.meta.dirname, 'src/offline/sw.ts'), formats: ['iife'], name: 'cafe', fileName: () => 'sw.js' },
          },
        })
      },
    },
  }
}

// In development the Go server runs on :8080 (make server-dev); proxy API calls to it.
export default defineConfig(({ mode }) => ({
  plugins: [react(), pdfjsFiles(), desktopModes.includes(mode) ? withoutBrowserFiles() : serviceWorker()],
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
