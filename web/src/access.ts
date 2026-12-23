import { createContext, useContext } from 'react'
import type { Access, User } from './api'

/** The signed-in user, for what they may do (B14.2). */
export const Me = createContext<User | undefined>(undefined)

/**
 * What the signed-in user may do. Servers from before B14.2 don't say: there, everyone
 * downloads and only admins change anything.
 */
export function mayDo(user?: User) {
  const admin = user?.isAdmin ?? false
  return { admin, download: user?.canDownload ?? true, upload: user?.canUpload ?? admin, edit: user?.canEdit ?? admin }
}

export const useMay = () => mayDo(useContext(Me))

/** What a new reader gets unless an admin says otherwise, as on the server. */
export const readerAccess: Access = {
  libraryIds: [], canDownload: true, canUpload: false, canEdit: false, maxAge: null, hideUnrated: true,
}

/** The age limits offered, by the ratings each one lets through. */
export const ageLimits: [number, string][] = [
  [0, 'Everyone'], [6, 'Up to 6'], [8, 'Up to 8 (PG)'], [10, 'Up to 10 (Everyone 10+)'], [13, 'Up to 13 (Teen)'],
  [15, 'Up to 15 (MA15+)'], [17, 'Up to 17 (Mature)'],
]

/** What a reader may do and see besides their libraries, for a list: "Uploads · up to age 13". */
export function accessText(a: Pick<Access, 'canDownload' | 'canUpload' | 'canEdit' | 'maxAge' | 'hideUnrated'>) {
  const age = a.maxAge == null ? '' : a.maxAge === 0 ? 'Rated for everyone' : `Up to age ${a.maxAge}`
  return [
    !a.canDownload && 'No downloads', a.canUpload && 'Adds books', a.canEdit && 'Edits details',
    age && (a.hideUnrated ? age : `${age}, and unrated`),
  ].filter(Boolean).join(' · ')
}
