const pagedCommands = [
  { action: 'first', keys: ['home'], label: 'Home', description: 'First page' },
  { action: 'last', keys: ['end'], label: 'End', description: 'Last page' },
  { action: 'go', keys: ['g'], label: 'G', description: 'Go to a page' },
  { action: 'zoomIn', keys: ['+', '='], label: '+ or =', description: 'Zoom in on the page' },
  { action: 'zoomOut', keys: ['-'], label: '−', description: 'Zoom out on the page' },
  { action: 'zoomReset', keys: ['0'], label: '0', description: 'Reset page zoom' },
] as const

export const pagedShortcuts = pagedCommands.map(({ label, description }): [string, string] => [label, description])

export function pagedCommand(key: string, shifted: boolean) {
  // '+' needs Shift on many layouts. Leave all other shifted keys alone.
  if (shifted && key !== '+') return undefined
  return pagedCommands.find(({ keys }) => (keys as readonly string[]).includes(key.toLowerCase()))?.action
}

export function pageFromInput(value: string, total: number): number | undefined {
  const text = value.trim()
  if (!/^[0-9]+$/.test(text)) return undefined
  const page = Number(text)
  return Number.isSafeInteger(page) && page >= 1 && page <= total ? page : undefined
}
