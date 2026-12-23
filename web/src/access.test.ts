import { describe, expect, it } from 'vitest'
import { accessText, mayDo, readerAccess } from './access'
import type { User } from './api'

const user = { id: 1, username: 'kit', isAdmin: false, disabled: false, createdAt: 0, libraryIds: [] } as unknown as User

describe('access', () => {
  it('follows what the server allows', () => {
    expect(mayDo({ ...user, ...readerAccess })).toEqual({ admin: false, download: true, upload: false, edit: false })
    expect(mayDo({ ...user, ...readerAccess, canDownload: false, canEdit: true })).toEqual({ admin: false, download: false, upload: false, edit: true })
  })
  it('falls back to roles for an older server', () => {
    expect(mayDo(user)).toEqual({ admin: false, download: true, upload: false, edit: false })
    expect(mayDo({ ...user, isAdmin: true })).toEqual({ admin: true, download: true, upload: true, edit: true })
    expect(mayDo(undefined).edit).toBe(false)
  })
  it('says what is unusual about a reader', () => {
    expect(accessText(readerAccess)).toBe('')
    expect(accessText({ ...readerAccess, canDownload: false, canUpload: true, maxAge: 13 })).toBe('No downloads · Adds books · Up to age 13')
    expect(accessText({ ...readerAccess, canEdit: true, maxAge: 0, hideUnrated: false })).toBe('Edits details · Rated for everyone, and unrated')
  })
})
