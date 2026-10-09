import "phoenix_html"
import "./confirm_dialog"
import {SidebarState} from "./sidebar_state"
import {Socket} from "phoenix"
import {LiveSocket} from "phoenix_live_view"
import {hooks as colocatedHooks} from "phoenix-colocated/realinvoice_cloud"
import topbar from "../vendor/topbar"
import SaladUI from "salad_ui"
import "salad_ui/components/dialog"
import "salad_ui/components/select"
import "salad_ui/components/tabs"
import "salad_ui/components/radio_group"
import "salad_ui/components/popover"
import "salad_ui/components/hover-card"
import "salad_ui/components/collapsible"
import "salad_ui/components/tooltip"
import "salad_ui/components/accordion"
import "salad_ui/components/slider"
import "salad_ui/components/switch"
import "salad_ui/components/dropdown_menu"
import "salad_ui/components/toast"
import "salad_ui/components/toast-flash"

const csrfToken = document.querySelector("meta[name='csrf-token']").getAttribute("content")
const liveSocket = new LiveSocket("/live", Socket, {
  longPollFallbackMs: 2500,
  params: {_csrf_token: csrfToken},
  hooks: {...colocatedHooks, SaladUI: SaladUI.SaladUIHook, SidebarState},
})

topbar.config({barColors: {0: "#c1571f"}, shadowColor: "rgba(0, 0, 0, .3)"})
window.addEventListener("phx:page-loading-start", _info => topbar.show(300))
window.addEventListener("phx:page-loading-stop", _info => topbar.hide())

liveSocket.connect()
window.liveSocket = liveSocket

// The standalone invoice print view shares this bundle with LiveView pages.
document.addEventListener("click", event => {
  if (event.target.closest("[data-invoice-print]")) window.print()
})

if (process.env.NODE_ENV === "development") {
  window.addEventListener("phx:live_reload:attached", ({detail: reloader}) => {
    reloader.enableServerLogs()

    // Hold "c" (caller) or "d" (definition) and click to open the HEEx source.
    let keyDown
    window.addEventListener("keydown", e => keyDown = e.key)
    window.addEventListener("keyup", _e => keyDown = null)
    window.addEventListener("click", e => {
      if (keyDown === "c") {
        e.preventDefault()
        e.stopImmediatePropagation()
        reloader.openEditorAtCaller(e.target)
      } else if (keyDown === "d") {
        e.preventDefault()
        e.stopImmediatePropagation()
        reloader.openEditorAtDef(e.target)
      }
    }, true)

    window.liveReloader = reloader
  })
}
