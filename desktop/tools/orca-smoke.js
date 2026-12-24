// A passive DOM probe. Only the native driver sends keyboard / pointer input.
let previousA11y
window.setInterval(() => {
  const active = document.activeElement
  const css = active && getComputedStyle(active)
  const label = active?.labels?.[0]
  const labelText = label && [...label.childNodes].filter(node => node !== active).map(node => node.textContent).join('').trim()
  const dialog = [...document.querySelectorAll('dialog[open]')].at(-1)
  const noteEditor = document.querySelector('[data-book-sidebar] form[aria-label="New note"]')
  const passage = dialog?.querySelector('textarea[readonly]')
  const pageText = dialog?.querySelector('[data-page-text] [dir=auto]')
  const slider = document.querySelector('[aria-label="Go to page"]')
  const viewport = document.querySelector('[data-zoom][data-layout]')
  const state = {
    path: location.pathname,
    heading: document.querySelector('main h1')?.textContent,
    focus: active?.getAttribute('aria-label') || labelText || active?.textContent?.trim().slice(0, 95),
    tag: active?.tagName,
    group: active?.closest('[role=radiogroup]')?.getAttribute('aria-label'),
    outline: css?.outlineStyle === 'solid' && parseFloat(css.outlineWidth) >= 2 && active.matches(':focus-visible'),
    ring: css?.boxShadow.includes('rgb(255, 255, 255)'),
    dialogue: dialog?.querySelector('h2')?.textContent,
    inside: Boolean(dialog?.contains(active)),
    sidebar: Boolean(document.querySelector('#reading-settings')),
    textSize: Number(document.querySelector('#reading-settings [data-setting="text-size"]')?.value) || 0,
    chapter: [...document.querySelectorAll('iframe:not([aria-hidden=true])')].find(frame => frame.contentDocument?.querySelector('h1'))
      ?.contentDocument?.querySelector('h1')?.textContent,
    textSelection: passage?.value.slice(passage.selectionStart, passage.selectionEnd),
    transcriptSize: pageText ? parseFloat(getComputedStyle(pageText).fontSize) : undefined,
    noteEditor: Boolean(noteEditor),
    quote: (dialog ?? noteEditor)?.querySelector('blockquote')?.textContent,
    noteSaved: document.querySelector('[aria-label="Saved notes"]')?.textContent?.includes('Orca note fixture') || false,
    savedNotes: document.querySelector('[aria-label="Saved notes"]')?.textContent?.slice(0, 95),
    searchInput: dialog?.querySelector('input[type=search]')?.value,
    theme: document.querySelector('[aria-label="Page colour"] [aria-checked=true]')?.getAttribute('aria-label'),
    warmth: Number(document.querySelector('main [data-setting=warmth]')?.value ?? 0),
    appTheme: document.documentElement.dataset.theme ?? 'system',
    value: ['SELECT', 'INPUT'].includes(active?.tagName) ? active.selectedOptions?.[0]?.textContent ?? active.value : undefined,
    background: document.querySelector('[data-reader-surface]') ?
      getComputedStyle(document.querySelector('[data-reader-surface]')).backgroundColor : undefined,
    page: Number(slider?.value) || 0,
    total: Number(slider?.max) || 0,
    ready: slider && !slider.disabled,
    zoom: Number(viewport?.dataset.zoom) || 0,
    scroll: viewport?.scrollTop ?? 0,
    pdf: Boolean(viewport?.querySelector('canvas')),
    alert: [...document.querySelectorAll('[role=alert]')].filter(el => el.getClientRects().length)
      .map(el => el.textContent.trim()).join(' ').slice(0, 240),
    notice: document.querySelector('footer [role=status]')?.textContent,
  }
  const encoded = JSON.stringify(state)
  if (encoded !== previousA11y) {
    previousA11y = encoded
    void fetch('/api/local/dev-log', { method: 'POST', body: `A11Y_STATE ${encoded}` }).catch(() => {})
  }
}, 85)
