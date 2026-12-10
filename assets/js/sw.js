// RealInvoice's service worker (served as /sw.js; see docs/OFFLINE.md).
//
// It does two things and nothing else:
//
//   * keeps the offline shell — the /offline page and the scripts, styles,
//     fonts and icons it loads — so the app opens with no network;
//   * when a page cannot be fetched because the network is gone, answers with
//     that shell instead of the browser's error page.
//
// It never stores a signed-in page or an API answer. Those carry business
// data, and the only copy of business data on this device is the one the
// offline app keeps in IndexedDB, which signing out erases.

const VERSION = "ri-shell-v1"
const SHELL = "/offline"
const ALWAYS = [SHELL, "/manifest.webmanifest", "/images/realinvoice-mark.svg",
  "/images/icon-192.png", "/images/icon-512.png"]

// Paths whose answers may be cached: static files only.
const STATIC = /^\/(assets|fonts|images)\/|^\/manifest\.webmanifest$/

// The shell page names its own assets (digested in production), so they are
// read off it rather than listed here, and the fonts off the stylesheet.
async function fillShell() {
  const cache = await caches.open(VERSION)
  await cache.addAll(ALWAYS.map(url => new Request(url, {cache: "reload"})))

  const html = await (await cache.match(SHELL)).text()
  const assets = [...html.matchAll(/(?:href|src)="(\/(?:assets|fonts|images)\/[^"]+)"/g)].map(m => m[1])

  const fonts = []
  for (const css of assets.filter(url => url.includes(".css"))) {
    const response = await fetch(css, {cache: "reload"})
    if (!response.ok) continue
    await cache.put(css, response.clone())
    const text = await response.text()
    for (const m of text.matchAll(/url\(["']?(\/fonts\/[^"')?#]+)/g)) fonts.push(m[1])
  }

  const rest = [...new Set([...assets.filter(url => !url.includes(".css")), ...fonts])]
  await Promise.all(rest.map(url =>
    fetch(url, {cache: "reload"}).then(r => r.ok && cache.put(url, r)).catch(() => {})
  ))
}

self.addEventListener("install", event => {
  event.waitUntil(fillShell().then(() => self.skipWaiting()))
})

self.addEventListener("activate", event => {
  event.waitUntil((async () => {
    for (const key of await caches.keys()) if (key !== VERSION) await caches.delete(key)
    await self.clients.claim()
  })())
})

// The online app asks for a refresh on each load, so a deploy that changes the
// shell or its assets reaches the offline copy without waiting for this file
// to change.
self.addEventListener("message", event => {
  if (event.data && event.data.type === "refresh-shell") {
    event.waitUntil(fillShell().catch(() => {}))
  }
})

self.addEventListener("fetch", event => {
  const request = event.request
  if (request.method !== "GET") return

  const url = new URL(request.url)
  if (url.origin !== self.location.origin) return

  if (request.mode === "navigate") {
    // Network first, always: an online visit must see the live page. Only when
    // there is no network does the shell answer, whatever the address.
    event.respondWith(
      fetch(request).catch(async () => (await caches.match(SHELL)) || Response.error())
    )
    return
  }

  if (STATIC.test(url.pathname)) {
    // Static files: from the cache when held, refreshed in the background.
    event.respondWith((async () => {
      const cache = await caches.open(VERSION)
      const held = await cache.match(request, {ignoreSearch: true})
      const fresh = fetch(request).then(response => {
        if (response.ok) cache.put(request, response.clone())
        return response
      })
      if (held) {
        event.waitUntil(fresh.catch(() => {}))
        return held
      }
      return fresh
    })())
  }
  // Anything else — /app/offline/*, /api/*, /live — goes to the network
  // untouched and is never stored.
})
