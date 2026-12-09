export function hexColor(value: unknown): string | undefined {
  return typeof value === 'string' && /^#[0-9a-f]{6}$/i.test(value) ? value.toUpperCase() : undefined
}

const channels = (hex: string) => [1, 3, 5].map((start) => parseInt(hex.slice(start, start + 2), 16))

export function mixColor(from: string, to: string, amount: number): string {
  const target = channels(to)
  return '#' + channels(from).map((channel, i) =>
    Math.round(channel + (target[i] - channel) * amount).toString(16).padStart(2, '0')).join('').toUpperCase()
}

export function luminance(color: string) {
  const [r, g, b] = channels(color).map((byte) => {
    const s = byte / 255
    return s <= 0.04045 ? s / 12.92 : ((s + 0.055) / 1.055) ** 2.4
  })
  return 0.2126 * r + 0.7152 * g + 0.0722 * b
}

export function contrast(foreground: string, background: string) {
  const first = luminance(foreground)
  const second = luminance(background)
  return (Math.max(first, second) + 0.05) / (Math.min(first, second) + 0.05)
}

export function contrastingInk(bg: string) {
  return luminance(bg) > 0.179 ? '#000000' : '#FFFFFF'
}

export function legibleColor(color: string, ink: string, surfaces: string[], minimum = 4.5) {
  for (let step = 0; step < 20; step++) {
    const adjusted = mixColor(color, ink, step / 20)
    if (surfaces.every((bg) => contrast(adjusted, bg) >= minimum)) return adjusted
  }
  return ink
}
