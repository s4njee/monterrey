// Run in a debug desktop build via MONTERREY_DEV_SCRIPT, in a disposable profile and with
// a keychain. Prepend the catalog to test, for example a Kavita on this computer:
//   globalThis.catalog = { url: 'http://127.0.0.1:5000/api/opds/<key>', book: 'Sample Series - Issue #2', path: ['All Libraries', 'Comics', 'Sample Series'] }
// `user` and `password` sign in; `secret` is what must never reach the page.
// `server: { address, username, password }` signs in to that Monterrey server first, and adds the
// catalog the page suggests for it.
// `place: true` sends the place to Kavita from the reader and the book's page. Use a throwaway one.
// See desktop/README.md.
;(async () => {
  const { server, place: sends, url, user, password, book, path = [], secret = url.split('/').pop() } = globalThis.catalog
  const log = body => fetch('/api/local/dev-log', { method: 'POST', body })
  const wait = ms => new Promise(resolve => setTimeout(resolve, ms))
  const assert = (condition, message) => { if (!condition) throw new Error(message) }
  const until = async (fn, description) => {
    for (let i = 0; i < 200; i++) {
      const value = await fn()
      if (value) return value
      await wait(100)
    }
    throw new Error(`Timeout waiting for ${description} at ${location.pathname}: ${document.querySelector('main')?.innerText.slice(0, 400)}`)
  }
  const field = text => [...document.querySelectorAll('main label')].find(l => l.textContent.startsWith(text))?.querySelector('input')
  const button = text => [...document.querySelectorAll('main button, main a')].find(b => b.textContent.trim() === text || b.getAttribute('aria-label') === text)
  const place = text => button(`Open ${text}`) ?? [...document.querySelectorAll('main li a')].find(a => a.textContent.startsWith(text))
  const set = (input, value) => {
    Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set.call(input, value)
    input.dispatchEvent(new Event('input', { bubbles: true }))
  }
  const hidden = () => assert(!secret || !(location.href + document.documentElement.outerHTML).includes(secret), 'The key reached the page')

  try {
    if (location.pathname.startsWith('/read/')) return
    await until(() => document.querySelector('main h1'), 'the first page')
    if (server) {
      const answer = await fetch('/api/local/server/sign-in', { method: 'POST', body: JSON.stringify(server) })
      assert(answer.ok, `Signing in to the server failed: ${await answer.text()}`)
    }
    await until(async () => {
      await fetch('/api/local/dev-menu?catalogs', { method: 'POST' })
      return location.pathname === '/catalogs'
    }, 'the Catalogs page')
    await until(() => field('Address'), 'the Add a catalog form')
    if (server) {
      (await until(() => document.querySelector('[aria-labelledby=catalogs-suggested] button'), 'the server’s suggestion')).click()
      await until(() => field('Address').value === url && field('User name').value === server.username, 'the suggestion’s address and user name')
    }
    set(field('Address'), url)
    set(field('Name'), 'Smoke')
    if (user) {
      set(field('User name'), user)
      await until(() => !field('Password').disabled, 'the password field')
      set(field('Password'), `${password}-wrong`)
      button('Add catalog').click()
      await until(() => document.querySelector('main [role=alert]')?.textContent.includes('didn’t accept'), 'a refused sign-in')
      await log('CATALOGS_REFUSED')
      await wait(1500)
      set(field(document.querySelector('main form').textContent.includes('PIN') ? 'PIN' : 'Password'), password)
    }
    button('Add catalog').click()
    await until(() => location.search.includes('catalog='), 'the catalog')
    for (const name of path) {
      (await until(() => place(name), name)).click()
      await until(() => !place(name) || document.querySelector('main h1').textContent.includes(name), `${name} to open`)
      hidden()
    }
    const read = await until(() => button(`Read ${book}`), `${book}`)
    hidden()
    await log('CATALOGS_SHELF')
    await wait(2500)
    read.click()
    await until(() => location.pathname.startsWith('/read/'), 'the reader')
    if (location.pathname.startsWith('/read/stream-')) {
      // Read without downloading (B13.4): pages, a spread, then Download to keep.
      const shown = () => [...document.querySelectorAll('[data-comic-page]')]
        .filter(page => page.querySelector('img')?.naturalWidth).map(page => page.dataset.comicPage).join()
      const key = name => window.dispatchEvent(new KeyboardEvent('keydown', { key: name, bubbles: true }))
      const control = text => [...document.querySelectorAll('button')].find(b => b.textContent.trim() === text)
      const counter = () => Number(document.body.innerText.match(/Page (\d+) of \d+/)?.[1])
      const first = await until(shown, 'the first streamed page')
      key('ArrowRight')
      const next = await until(() => shown() !== first && shown(), 'the next page')
      hidden()
      await log(`CATALOGS_STREAM ${first} then ${next}, ${document.querySelector('[data-comic-page] img').naturalWidth} px`)
      await wait(2500)
      const streamed = location.pathname
      const place = counter()
      assert(place > 1, `Still at page ${place}`)
      if (sends) {
        control('Send place to Kavita').click()
        await until(() => control('Place sent'), 'the place to be sent')
        await log(`CATALOGS_PLACE ${place}`)
      }
      control('Download to keep').click()
      await until(() => location.pathname.startsWith('/read/') && location.pathname !== streamed, 'the kept copy')
      await until(() => counter() === place, `page ${place} of the kept copy`)
      assert(!control('Download to keep'), 'A kept comic still offers to download')
      const library = await fetch('/api/books').then(r => r.json())
      assert(library.items.some(item => location.pathname.endsWith(item.id)), 'The kept comic isn’t in the library')
      if (sends) {
        history.pushState(null, '', location.pathname.replace('/read/', '/books/'))
        dispatchEvent(new PopStateEvent('popstate'))
        ;(await until(() => control('Your place in Smoke…'), 'the book’s page')).click()
        const both = await until(() => [...document.querySelectorAll('p')].find(p => p.textContent.startsWith('In Smoke:')), 'both places')
        assert(both.textContent.includes(`Here: page ${place} of`), both.textContent)
        await log(`CATALOGS_PLACES ${both.textContent}`)
        await wait(1500)
      }
    }
    await log('CATALOGS_PASS')
  } catch (error) {
    await log(`CATALOGS_FAIL ${error.message}`)
  }
})()
