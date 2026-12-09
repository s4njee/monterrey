export const settingsRequest = 'monterrey:settings'

export type SettingsRequest = { reading?: boolean; trigger?: HTMLElement; fallback?: HTMLElement | null }

export function openDesktopSettings(detail: SettingsRequest = {}) {
  window.dispatchEvent(new CustomEvent<SettingsRequest>(settingsRequest, { detail }))
}

export const settingsShortcut = /Mac/.test(navigator.platform) ? '⌘+,' : 'Ctrl+,'

export function isSettingsShortcut(event: KeyboardEvent) {
  const mac = /Mac/.test(navigator.platform)
  return event.key === ',' && (mac ? event.metaKey && !event.ctrlKey : event.ctrlKey && !event.metaKey) &&
    !event.altKey && !event.shiftKey && !event.isComposing && !event.defaultPrevented
}
