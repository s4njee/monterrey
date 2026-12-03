import { describe, expect, it } from 'vitest'
import { errorMessage } from './api'

describe('errorMessage', () => {
  it("uses the server's own message", () => {
    expect(errorMessage(413, { error: 'files must be 512 MiB or smaller' }, '')).toBe('files must be 512 MiB or smaller')
  })
  it("explains a proxy's upload limit", () => {
    expect(errorMessage(413, {}, '')).toMatch(/too large/)
  })
  it('explains an unreachable server behind a proxy', () => {
    expect(errorMessage(502, {}, '')).toMatch(/isn't reachable/)
    expect(errorMessage(530, {}, '')).toMatch(/isn't reachable/)
  })
  it('never comes back empty', () => {
    expect(errorMessage(418, {}, '')).toBe('The request failed (HTTP 418).')
    expect(errorMessage(400, null, 'Bad Request')).toBe('Bad Request')
  })
})
