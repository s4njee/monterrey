import decode, { init } from '@jsquash/avif/decode.js'
import wasm from '@jsquash/avif/codec/dec/avif_dec.wasm?url'
import { avifOutputSize, checkAvifDimensions } from './avifDimensions'

self.onmessage = async ({ data }: MessageEvent<{ bytes: ArrayBuffer; width: number }>) => {
  try {
    checkAvifDimensions(data.bytes)
    await init({ locateFile: () => new URL(wasm, self.location.href).href })
    const image = await decode(data.bytes)
    if (!image || image.width > 16_384 || image.height > 16_384 || image.width * image.height > 24_000_000) {
      throw new Error('Unsupported AVIF dimensions')
    }
    const size = avifOutputSize(image.width, image.height, data.width)
    if (size.width === image.width && size.height === image.height) {
      self.postMessage(image, { transfer: [image.data.buffer] })
      return
    }
    const result = new ImageData(size.width, size.height)
    // Bilinear filtering without a second source-size canvas or copy into the webview.
    for (let y = 0; y < size.height; y++) {
      const atY = Math.max(0, (y + .5) * image.height / size.height - .5)
      const y0 = Math.floor(atY)
      const y1 = Math.min(y0 + 1, image.height - 1)
      for (let x = 0; x < size.width; x++) {
        const atX = Math.max(0, (x + .5) * image.width / size.width - .5)
        const x0 = Math.floor(atX)
        const x1 = Math.min(x0 + 1, image.width - 1)
        const out = 4 * (y * size.width + x)
        const fx = atX - x0, fy = atY - y0
        for (let c = 0; c < 4; c++) {
          const a = (1 - fx) * image.data[4 * (y0 * image.width + x0) + c] + fx * image.data[4 * (y0 * image.width + x1) + c]
          const b = (1 - fx) * image.data[4 * (y1 * image.width + x0) + c] + fx * image.data[4 * (y1 * image.width + x1) + c]
          result.data[out + c] = (1 - fy) * a + fy * b
        }
      }
    }
    self.postMessage(result, { transfer: [result.data.buffer] })
  } catch {
    self.postMessage(null)
  }
}
