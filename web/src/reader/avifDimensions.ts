/** Refuse oversized images before initializing the decoder. AVIF stores its
 * image extents in ISO BMFF Item Spatial Extents properties. */
export function checkAvifDimensions(bytes: ArrayBuffer) {
  const data = new DataView(bytes)
  let count = 0
  function boxes(at: number, end: number, depth: number) {
    while (at + 8 <= end) {
      const kind = data.getUint32(at + 4)
      let size = data.getUint32(at)
      let header = 8
      if (size === 1) {
        if (at + 16 > end || data.getUint32(at + 8) !== 0) throw new Error('Invalid AVIF box')
        size = data.getUint32(at + 12)
        header = 16
      } else if (size === 0) size = end - at
      if (size < header || at + size > end) throw new Error('Invalid AVIF box')
      const start = at + header
      switch (kind) {
        case 0x6d657461: // meta
          if (depth === 0) boxes(start + 4, at + size, 1)
          break
        case 0x69707270: // iprp
        case 0x6970636f: // ipco
          if (depth === 1 || depth === 2) boxes(start, at + size, depth + 1)
          break
        case 0x69737065: { // ispe
          if (depth !== 3 || start + 12 > at + size) break
          const width = data.getUint32(start + 4)
          const height = data.getUint32(start + 8)
          if (!width || !height || width > 16_384 || height > 16_384 || width * height > 24_000_000) {
            throw new Error('AVIF page exceeds the image size limit')
          }
          count++
          break
        }
      }
      at += size
    }
  }
  boxes(0, bytes.byteLength, 0)
  if (!count) throw new Error('No AVIF image dimensions')
}

export function avifOutputSize(width: number, height: number, requested: number) {
  const pixels = 4_000_000
  const scale = Math.min(1, Math.max(1, Math.min(4096, requested)) / width, 4096 / height, Math.sqrt(pixels / (width * height)))
  return { width: Math.max(1, Math.floor(width * scale)), height: Math.max(1, Math.floor(height * scale)) }
}
