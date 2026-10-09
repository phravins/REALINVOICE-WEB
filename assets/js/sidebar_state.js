// Remembers whether the main sidebar is collapsed.
//
// SaladUI collapses the sidebar on the client only (a JS.toggle_attribute on
// data-state / data-collapsible), and every navigation mounts a LiveView whose
// layout renders it expanded again. This hook re-applies the remembered state
// after each mount, through this.js() so LiveView keeps the attributes across
// later patches, and saves every toggle the trigger button makes.

const KEY = "ri:sidebar"
const SIDEBAR_ID = "main-sidebar"

function read() {
  try {
    return localStorage.getItem(KEY)
  } catch (_error) {
    return null
  }
}

function write(state) {
  try {
    localStorage.setItem(KEY, state)
  } catch (_error) {
    // Private mode or blocked storage: the toggle still works, it just isn't remembered.
  }
}

const collapsibleFor = state => (state === "collapsed" ? "icon" : "none")

// Before LiveView connects, set the attributes directly so a full reload does
// not show the sidebar open and then snap it shut.
const early = document.getElementById(SIDEBAR_ID)
const stored = read()
if (early && stored && early.getAttribute("data-state") !== stored) {
  early.setAttribute("data-state", stored)
  early.setAttribute("data-collapsible", collapsibleFor(stored))
}

export const SidebarState = {
  mounted() {
    this.apply()

    this.observer = new MutationObserver(() => {
      const sidebar = document.getElementById(SIDEBAR_ID)
      const state = sidebar && sidebar.getAttribute("data-state")
      if (state === "collapsed" || state === "expanded") write(state)
    })

    const sidebar = document.getElementById(SIDEBAR_ID)
    if (sidebar) this.observer.observe(sidebar, {attributes: true, attributeFilter: ["data-state"]})
  },

  updated() {
    this.apply()
  },

  destroyed() {
    if (this.observer) this.observer.disconnect()
  },

  apply() {
    const sidebar = document.getElementById(SIDEBAR_ID)
    const state = read()
    if (!sidebar || (state !== "collapsed" && state !== "expanded")) return
    if (sidebar.getAttribute("data-state") === state) return

    this.js().setAttribute(sidebar, "data-state", state)
    this.js().setAttribute(sidebar, "data-collapsible", collapsibleFor(state))
  },
}
