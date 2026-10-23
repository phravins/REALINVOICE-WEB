// Loaded synchronously in <head> (not deferred) so the saved theme is applied
// before first paint. Kept out of the HTML so the CSP can forbid inline script.
(() => {
  const root = document.documentElement
  const systemTheme = () => (matchMedia("(prefers-color-scheme: dark)").matches ? "dark" : "light")

  // `data-theme` is Phoenix's convention; the `dark` class is what SaladUI's
  // design tokens key off. Keep both in step.
  const applyTheme = theme => {
    const resolved = theme === "system" ? systemTheme() : theme
    root.setAttribute("data-theme", resolved)
    root.setAttribute("data-theme-source", theme === "system" ? "system" : "user")
    root.classList.toggle("dark", resolved === "dark")
  }

  const setTheme = theme => {
    if (theme === "system") localStorage.removeItem("phx:theme")
    else localStorage.setItem("phx:theme", theme)
    applyTheme(theme)
  }

  applyTheme(localStorage.getItem("phx:theme") || "system")

  window.addEventListener("storage", e => e.key === "phx:theme" && applyTheme(e.newValue || "system"))

  window.addEventListener("phx:set-theme", e => {
    const requested = e.target.dataset.phxTheme
    setTheme(requested === "toggle" ? (root.classList.contains("dark") ? "light" : "dark") : requested)
  })

  matchMedia("(prefers-color-scheme: dark)").addEventListener("change", () => {
    if (root.getAttribute("data-theme-source") === "system") applyTheme("system")
  })
})()
