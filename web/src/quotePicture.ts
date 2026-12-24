/** A quote as a picture, with its title and author (B7.7). */
export async function drawQuote(canvas: HTMLCanvasElement, quote: string, title: string, author: string, dark: boolean) {
  const width = 1080, edge = 96, room = width - 2 * edge
  const words = quote.replace(/\s+/g, ' ').trim()
  const size = words.length < 120 ? 64 : words.length < 300 ? 50 : words.length < 700 ? 40 : 32
  const fonts = { quote: `400 ${size}px Literata, Georgia, serif`, title: '500 34px Literata, Georgia, serif',
    author: '400 28px "DM Sans", system-ui, sans-serif' }
  await Promise.all(Object.values(fonts).map((font) => document.fonts.load(font).catch(() => {})))
  const context = canvas.getContext('2d')!
  const wrap = (text: string, font: string, most = Infinity) => {
    context.font = font
    const lines: string[] = []
    let line = ''
    // Between words, or between characters where there are none, as in Japanese.
    const parts = [...new Intl.Segmenter(undefined, { granularity: 'word' }).segment(text)].map(({ segment }) => segment)
      .flatMap((part) => context.measureText(part).width > room ? [...part] : [part])
    for (const part of parts) {
      if (line && context.measureText(line + part.trimEnd()).width > room && part.trim()) { lines.push(line.trimEnd()); line = '' }
      line += line ? part : part.trimStart()
    }
    if (line.trim()) lines.push(line.trimEnd())
    if (lines.length > most) { lines.length = most; lines[most - 1] = `${lines[most - 1].replace(/\s+\S*$/, '')}…` }
    return lines
  }
  const quoted = wrap(`“${words}”`, fonts.quote, 26), titled = wrap(title, fonts.title, 3), authored = author ? wrap(author, fonts.author, 2) : []
  const step = Math.round(size * 1.45)
  const text = quoted.length * step + 72 + titled.length * 44 + authored.length * 40
  const height = Math.max(1080, text + 2 * edge)
  canvas.width = width
  canvas.height = height
  context.fillStyle = dark ? '#110C09' : '#F5EEE1'
  context.fillRect(0, 0, width, height)
  context.textBaseline = 'top'
  let y = Math.round((height - text) / 2)
  const write = (lines: string[], font: string, color: string, by: number) => {
    context.font = font
    context.fillStyle = color
    for (const line of lines) { context.fillText(line, edge, y); y += by }
  }
  write(quoted, fonts.quote, dark ? '#ECDCC0' : '#3B2A1E', step)
  context.fillStyle = dark ? '#E0A04A' : '#9E4721'
  context.fillRect(edge, y + 30, 72, 4)
  y += 72
  write(titled, fonts.title, dark ? '#ECDCC0' : '#3B2A1E', 44)
  write(authored, fonts.author, dark ? '#A08A6C' : '#7A6553', 40)
}
