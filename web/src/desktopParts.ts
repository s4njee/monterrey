type Parts = typeof import('./desktopKit')

/** The desktop's own components, once loadParts has read them; empty in a browser. */
export const parts = {} as Parts

/** Reads them, before the app is first drawn on the desktop. */
export async function loadParts() {
  Object.assign(parts, await import('./desktopKit'))
}
