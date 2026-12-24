import { expect, test, vi } from 'vitest'
vi.stubGlobal('localStorage', { getItem: () => null })
const { arrowStep, parseInput } = await import('./inputSettings')

test('unreadable settings fall back one by one', () => {
  const usual = { wheel: 'turn', arrows: 'sides', motion: 'system' }
  for (const saved of [null, '', '{', '[]', 'null', '{"wheel":"toString"}']) expect(parseInput(saved)).toEqual(usual)
  expect(parseInput('{"wheel":"off","arrows":"up","motion":"reduced"}')).toEqual({ ...usual, wheel: 'off', motion: 'reduced' })
})

test('arrow keys turn pages the way that was chosen', () => {
  const steps = (arrows: Parameters<typeof arrowStep>[1], rtl: boolean) =>
    ['arrowleft', 'arrowright', 'arrowup', 'arrowdown', 'pagedown'].map((key) => arrowStep(key, arrows, rtl))
  expect(steps('sides', false)).toEqual([-1, 1, undefined, undefined, undefined])
  expect(steps('sides', true)).toEqual([1, -1, undefined, undefined, undefined])
  expect(steps('all', true)).toEqual([1, -1, -1, 1, undefined])
  expect(steps('forward', true)).toEqual([-1, 1, -1, 1, undefined])
  expect(steps('off', false)).toEqual([0, 0, undefined, undefined, undefined])
})
