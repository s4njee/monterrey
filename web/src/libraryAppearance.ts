import { deviceSetting } from './deviceSetting'

// Cover width in px. Keep the original shelf key and defaults.
export const coverMin = 90
export const coverMax = 280

const cover = deviceSetting('monterrey.coverWidth', (saved) => {
  const width = Number(saved)
  return width >= coverMin && width <= coverMax ? width : window.innerWidth <= 600 ? 100 : 150
}, String)

export const useCoverWidth = () => [cover.use(), (next: number) => cover.set(() => next)] as const

export const sorts = { recent: 'Recent', added: 'Recently added', title: 'Title', author: 'Author', progress: 'Progress' }
export type Sort = keyof typeof sorts
export const sortOf = (value: string | null): Sort | undefined =>
  value !== null && Object.hasOwn(sorts, value) ? value as Sort : undefined

const sort = deviceSetting<Sort>('monterrey.shelfSort', (saved) => sortOf(saved) ?? 'recent', String)
/** The order shelves open in, set in the desktop's Settings (B17.1). */
export const defaultSort = sort.get
export const useDefaultSort = () => [sort.use(), (next: Sort) => sort.set(() => next)] as const
