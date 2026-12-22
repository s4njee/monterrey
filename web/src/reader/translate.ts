// Translating a selection (backlog B4.6). A browser has no translator of the
// system's to hand text to, so a service opens instead, once the reader has
// chosen it and agreed to send it text. Shared with the app: design/lookup.json.

export const TRANSLATE_MAX = 1500

export const translateServices = [
  { id: 'google', name: 'Google Translate', url: 'https://translate.google.com/?sl=auto&tl={to}&op=translate&text={text}' },
  { id: 'deepl', name: 'DeepL', url: 'https://www.deepl.com/translator#auto/{to}/{text}' },
  { id: 'bing', name: 'Bing Translator', url: 'https://www.bing.com/translator?from=auto&to={to}&text={text}' },
] as const
export type TranslateService = typeof translateServices[number]['id']

/** The language to translate to: [tag]'s primary subtag, or English. */
export function translateTo(tag?: string) {
  const primary = tag?.split('-')[0]?.toLowerCase() ?? ''
  return /^[a-z]{2,3}$/.test(primary) ? primary : 'en'
}

/** The text sent: one line, and not cut inside a character. */
export function translateText(text: string) {
  return text.replace(/\s+/g, ' ').trim().slice(0, TRANSLATE_MAX).replace(/[\ud800-\udbff]$/, '')
}

export function translateUrl(service: string, text: string, to?: string) {
  const found = translateServices.find((s) => s.id === service)
  return found ? found.url.replace('{to}', () => translateTo(to)).replace('{text}', () => encodeURIComponent(translateText(text))) : null
}

const serviceKey = 'monterrey.translate.service'
let chosen: TranslateService | undefined

/** The service the reader agreed to send text to; undefined asks first. */
export function chosenService(): TranslateService | undefined {
  try { return translateServices.find((s) => s.id === localStorage.getItem(serviceKey))?.id ?? chosen }
  catch { return chosen }
}

export function chooseService(service: TranslateService | undefined) {
  chosen = service
  try {
    if (service) localStorage.setItem(serviceKey, service)
    else localStorage.removeItem(serviceKey)
  } catch { /* Kept for this session only. */ }
}
