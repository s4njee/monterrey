// Sizes and times for the upload progress bar, and the files it takes.

/** What Uploads takes. */
export const BOOK_FILES = '.epub,.pdf,.cbz,.cbr,.cb7,.cbt,.mobi,.azw,.azw3,.prc,.fb2,.fbz,.txt,.md,.markdown,.html,.htm'

export function formatBytes(bytes: number): string {
  if (bytes < 1024) return `${Math.round(bytes)} B`
  const units = ['KB', 'MB', 'GB']
  let value = bytes / 1024
  let unit = 0
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024
    unit++
  }
  return `${value < 10 ? value.toFixed(1) : Math.round(value)} ${units[unit]}`
}

export function formatDuration(seconds: number): string {
  if (seconds < 60) return `${Math.max(1, Math.round(seconds))} s`
  if (seconds < 3600) return `about ${Math.round(seconds / 60)} min`
  const hours = Math.floor(seconds / 3600)
  return `about ${hours} h ${Math.round((seconds % 3600) / 60)} min`
}
