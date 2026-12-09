// Observes the shell. All menu and shortcut input comes from the native test.
let previous
window.setInterval(() => {
  const state = {
    path: location.pathname,
    ready: Boolean(document.querySelector('main h1')),
    find: document.activeElement?.getAttribute('aria-label') === 'Search books',
    help: [...document.querySelectorAll('dialog[open] h2')].some(h => h.textContent === 'Keyboard shortcuts'),
  }
  const encoded = JSON.stringify(state)
  if (encoded !== previous) {
    previous = encoded
    void fetch('/api/local/dev-log', { method: 'POST', body: `VER_SHELL ${encoded}` }).catch(() => {})
  }
}, 85)
