// Looking up a selected word (backlog F6.2, R4.7): on the web, in Wiktionary. The rules and
// their cases are shared with the app: design/lookup.json.

export const MAX_WORDS = 4
export const MAX_LENGTH = 60

/** The word or short phrase to look up in [text], or null when it isn't one. */
export function lookupTerm(text: string): string | null {
  const term = text.replace(/\s+/g, ' ').replace(/^[^\p{L}\p{N}]+|[^\p{L}\p{N}]+$/gu, '')
  if (!term || !/\p{L}/u.test(term) || term.length > MAX_LENGTH) return null
  return term.split(' ').length <= MAX_WORDS ? term : null
}

export function wiktionaryEdition(language?: string | null) {
  const primary = language?.split('-')[0]?.toLowerCase() ?? ''
  return /^[a-z]{2,3}$/.test(primary) ? primary : 'en'
}

/** Wiktionary's search for [term], in the book's [language] (a BCP 47 tag) or English. */
export function wiktionaryUrl(term: string, language?: string | null) {
  return `https://${wiktionaryEdition(language)}.wiktionary.org/w/index.php?search=${encodeURIComponent(term)}`
}

const lookupNoticeKey = 'monterrey.wiktionary.notice.accepted'
let acceptedThisSession = false

export function acceptedLookupNotice() {
  try { return acceptedThisSession || localStorage.getItem(lookupNoticeKey) === '1' }
  catch { return acceptedThisSession }
}

export function acceptLookupNotice() {
  acceptedThisSession = true
  try { localStorage.setItem(lookupNoticeKey, '1') }
  catch { /* A webview that cannot store preferences will ask again on restart. */ }
}
