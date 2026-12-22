// The toolkit scales text with zoom on the book's body, which scales vh as
// well. reader-pages.css divides its picture heights by --monterrey-zoom so a
// picture still fits the page at any text size (B3.3).
export function markZoom(doc: Document) {
  const view = doc.defaultView
  if (!view || !doc.body) return
  const zoom = Number.parseFloat(view.getComputedStyle(doc.body).zoom)
  const value = Number.isFinite(zoom) && zoom > 0 ? String(zoom) : '1'
  if (doc.documentElement.style.getPropertyValue('--monterrey-zoom') !== value) {
    doc.documentElement.style.setProperty('--monterrey-zoom', value)
  }
}
