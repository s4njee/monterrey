import type { ReadingLocator } from '../api'

export type NoteTarget = { kind: 'text'; text: string; locator: ReadingLocator } | { kind: 'page'; page: number; locator?: ReadingLocator }
export type BookNote = { id: string; body: string; tags?: string[]; target: NoteTarget; createdAt: number; updatedAt: number }

export const notePage = (target: NoteTarget) => target.kind === 'page' ? target.page : target.locator.locations?.position
