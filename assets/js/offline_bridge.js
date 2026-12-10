// The online app's side of offline mode (see docs/OFFLINE.md):
//
//   * registers the service worker and asks it to refresh the offline shell;
//   * while someone is signed in, keeps this device's copy up to date and
//     sends anything made offline that is still waiting;
//   * on signing out, erases that copy before the request goes — warning
//     first if changes made offline have not been sent.

import * as store from "./offline/store"
import * as sync from "./offline/sync"

const signedIn = () => !!document.getElementById("app-shell")

export function startOfflineBridge() {
  if (!("serviceWorker" in navigator) || !("indexedDB" in window)) return

  navigator.serviceWorker.register("/sw.js").then(() => navigator.serviceWorker.ready).then(reg => {
    reg.active?.postMessage({type: "refresh-shell"})
  }).catch(() => {})

  if (signedIn()) {
    const warm = () => sync.sync().catch(() => {})
    ;(window.requestIdleCallback || (fn => setTimeout(fn, 1500)))(warm)
    window.addEventListener("online", warm)
    setInterval(() => navigator.onLine && warm(), 5 * 60 * 1000)
  }

  // Capture phase, so this runs before phoenix_html turns the click into the
  // DELETE request.
  document.addEventListener("click", async event => {
    const link = event.target.closest('a[href="/users/log-out"]')
    if (!link || link.dataset.offlineWiped === "1") return
    event.preventDefault()
    event.stopImmediatePropagation()

    let waiting = 0
    try {
      if ((await store.outboxCount()) > 0 && navigator.onLine) await sync.flush().catch(() => {})
      waiting = await store.outboxCount()
    } catch (_e) { /* nothing stored */ }

    if (waiting > 0) {
      const sure = window.confirm(
        `${waiting} change${waiting === 1 ? "" : "s"} made offline ${waiting === 1 ? "has" : "have"} not been sent ` +
        "and will be lost if you sign out now. Sign out anyway?")
      if (!sure) return
    }

    await store.wipe().catch(() => {})
    link.dataset.offlineWiped = "1"
    link.click()
  }, true)
}
