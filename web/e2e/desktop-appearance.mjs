// Run against Vite with its normal frontend. Only the native API is stubbed:
// node web/e2e/desktop-appearance.mjs http://localhost:5173
import assert from 'node:assert/strict'
import { chromium } from 'playwright-core'

function luminance(hex) {
  const linear = [1, 3, 5].map((start) => {
    const value = Number.parseInt(hex.slice(start, start + 2), 16) / 255
    return value <= 0.04045 ? value / 12.92 : ((value + 0.055) / 1.055) ** 2.4
  })
  return linear[0] * 0.2126 + linear[1] * 0.7152 + linear[2] * 0.0722
}

function contrast(a, b) {
  const levels = [luminance(a), luminance(b)]
  return (Math.max(...levels) + 0.05) / (Math.min(...levels) + 0.05)
}

const browser = await chromium.launch({ executablePath: process.env.CHROME ?? '/usr/bin/google-chrome-stable' })
try {
  const context = await browser.newContext({ colorScheme: 'light' })
  context.setDefaultTimeout(8000)
  await context.addInitScript(() => { window.__MONTERREY_DESKTOP__ = { version: 1 } })
  await context.route('**/api/**', (route) => {
    const fixtures = {
      '/api/local/profile': { recovery: {}, writes: {}, startup: null },
      '/api/setup': { needsSetup: false },
      '/api/me': { user: { id: 1 } },
      '/api/local/open-events': { batches: [], navigation: null },
      '/api/local/gutenberg': { items: [], total: 0 },
      '/api/me/settings': { settings: {}, version: 2, updatedAt: 0 },
    }
    return route.fulfill({ json: fixtures[new URL(route.request().url()).pathname] ?? {} })
  })
  const page = await context.newPage()
  const token = (name, window = page) => window.evaluate((key) => getComputedStyle(document.documentElement)
    .getPropertyValue(`--color-${key}`).trim().toUpperCase(), name)
  const base = process.argv[2] ?? 'http://localhost:5173'
  async function appearance(window) {
    await window.goto(new URL('/gutenberg', base).href)
    await window.getByRole('button', { name: 'Settings', exact: true }).click()
    const picker = window.getByRole('combobox', { name: 'App theme' })
    await picker.waitFor()
    return picker
  }
  const picker = await appearance(page)
  assert.equal(await picker.inputValue(), 'system')
  assert.equal(await token('bg'), '#F5EEE1')
  await page.emulateMedia({ colorScheme: 'dark' })
  await page.getByText('Interface preview · Follow system · Paper Night').waitFor()
  assert.equal(await token('bg'), '#110C09')

  const expected = { paper: '#F5EEE1', 'paper-night': '#110C09', slate: '#171E29' }
  for (const colorScheme of ['light', 'dark']) {
    for (const mode of ['no-preference', 'more']) {
      await page.emulateMedia({ colorScheme, contrast: mode })
      for (const choice of ['system', ...Object.keys(expected)]) {
        await picker.selectOption(choice)
        const label = `${choice}, OS ${colorScheme}, contrast ${mode}`
        const current = choice === 'system' ? colorScheme === 'dark' ? 'paper-night' : 'paper' : choice
        const bg = await token('bg')
        const panel = await token('surface')
        assert.equal(bg, expected[current], label)
        const floor = mode === 'more' ? 7 : 4.5
        for (const name of ['ink', 'text-secondary', 'text-tertiary', 'text-faint', 'accent']) {
          const foreground = await token(name)
          assert.ok(Math.min(contrast(foreground, bg), contrast(foreground, panel)) >= floor, `${label}: ${name} fell below ${floor}:1`)
        }
        assert.ok(contrast(await token('on-accent'), await token('accent')) >= floor, `${label}: accent button text`)
        assert.ok(contrast(await token('focus-ring'), await token('focus-offset')) >= 3, `${label}: focus indicator`)
        if (mode === 'more') {
          const border = await token('line-button')
          assert.ok(Math.min(contrast(border, bg), contrast(border, panel)) >= 3, `${label}: button border`)
        }
      }
    }
  }

  const otherWindow = await context.newPage()
  const otherPicker = await appearance(otherWindow)
  await picker.selectOption('slate')
  await page.emulateMedia({ colorScheme: 'light', contrast: 'more' })
  await otherWindow.getByText('Interface preview · Slate').waitFor()
  assert.equal(await token('bg', otherWindow), '#171E29')
  await otherPicker.selectOption('paper')
  await page.getByText('Interface preview · Paper', { exact: true }).waitFor()
  assert.equal(await picker.inputValue(), 'paper')

  await page.getByRole('button', { name: 'Reading', exact: true }).click()
  const warmth = page.getByRole('slider', { name: 'Warmth' })
  const preview = page.getByRole('figure', { name: 'Page colour preview' })
  const samplePaper = () => preview.evaluate((el) => getComputedStyle(el).getPropertyValue('--preview-paper').trim())
  const cool = await samplePaper()
  await warmth.focus()
  await warmth.press('End')
  assert.notEqual(await samplePaper(), cool)
  await warmth.press('Home')
  assert.equal(await samplePaper(), cool)

  await page.getByRole('button', { name: 'Appearance', exact: true }).click()
  await page.getByRole('button', { name: 'New palette…' }).click()
  await page.getByLabel('Palette name').fill('Contrast preview')
  await page.getByLabel('Starting theme').selectOption('slate')
  await page.locator('input[type=color]').last().fill('#718499')
  const customPreview = page.getByRole('figure', { name: 'Contrast preview preview' })
  const previewAccent = () => customPreview.evaluate((el) => getComputedStyle(el).getPropertyValue('--color-accent').trim())
  await page.emulateMedia({ contrast: 'no-preference' })
  const normalAccent = await previewAccent()
  await page.emulateMedia({ contrast: 'more' })
  await page.waitForFunction((normal) => {
    const preview = document.querySelector('figure[aria-label="Contrast preview preview"]')
    return getComputedStyle(preview).getPropertyValue('--color-accent').trim() !== normal
  }, normalAccent)
  const highAccent = await previewAccent()
  assert.equal(await token('bg'), '#F5EEE1', 'Custom draft changed the live app')
  await page.getByRole('button', { name: 'Save and use palette' }).click()
  assert.equal(await token('accent'), highAccent, 'Saved palette looks different from the draft at increased contrast')

  await picker.selectOption('slate')
  await page.emulateMedia({ forcedColors: 'active' })
  await picker.focus()
  await page.keyboard.press('Tab')
  assert.equal(await page.evaluate(() => matchMedia('(forced-colors: active)').matches), true)
  assert.equal(await page.evaluate(() => getComputedStyle(document.activeElement).outlineStyle), 'solid')
  assert.equal(await picker.inputValue(), 'slate')
  console.log('ok   live system appearance, contrast matrix, custom preview, two-window preferences, keyboard warmth and forced-colors focus')
} finally {
  await browser.close()
}
