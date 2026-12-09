// Browsing comics by decade (backlog-comics C3.2): what the library URL may hold.

export type DecadeOrder = 'published' | 'grouped'

/** A decade for the URL: a year ending in 0 ("1960" is 1960–1969), or "undated". */
export const isDecade = (value: string) => /^[12]\d\d0$/.test(value) || value === 'undated'

/** The years of a decade, for its year chips. */
export const yearsOf = (decade: string) => Array.from({ length: 10 }, (_, i) => String(Number(decade) + i))
