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

/** The text-size step for a key held with Ctrl or Command (B3.7); 0 is back to the default. */
export function textSizeKey(key: string): -1 | 0 | 1 | undefined {
  return key === '+' || key === '=' ? 1 : key === '-' || key === '_' ? -1 : key === '0' ? 0 : undefined
}
