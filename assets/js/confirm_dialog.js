// The app's own confirm box for every element with data-confirm.
//
// phoenix_html turns a click on [data-confirm] into a cancellable
// "phoenix.link.click" event and, by default, answers it with window.confirm.
// Listening in the capture phase on window runs before that default handler:
// stopPropagation keeps the browser box from opening, preventDefault cancels
// the click (so neither LiveView nor a form submit sees it). If the user
// confirms, the element is clicked again with data-confirm lifted for that one
// click, so buttons, phx-click, phx-submit and data-method links all behave
// exactly as before.
//
// Optional attributes on the element:
//   data-confirm-title  heading (default "Please confirm")
//   data-confirm-ok     confirm button label (default "Confirm")
//   data-confirm-tone   "danger" for a red confirm button

const dialog = () => document.getElementById("app-confirm")

function open(el) {
  const box = dialog()
  if (!box || typeof box.showModal !== "function") return false

  const danger = el.getAttribute("data-confirm-tone") === "danger"
  const okLabel = el.getAttribute("data-confirm-ok") || "Confirm"
  const ok = box.querySelector("#app-confirm-ok")
  const okDanger = box.querySelector("#app-confirm-ok-danger")

  box.querySelector("#app-confirm-title").textContent =
    el.getAttribute("data-confirm-title") || "Please confirm"
  box.querySelector("#app-confirm-message").textContent = el.getAttribute("data-confirm")

  ok.hidden = danger
  okDanger.hidden = !danger
  ok.textContent = okLabel
  okDanger.textContent = okLabel
  box.querySelector('[data-confirm-icon="default"]').hidden = danger
  box.querySelector('[data-confirm-icon="danger"]').hidden = !danger

  box.returnValue = ""
  box.addEventListener("close", () => {
    if (box.returnValue === "ok" && el.isConnected) proceed(el)
  }, {once: true})

  box.showModal()
  // A destructive action starts on Cancel, so Enter never confirms by accident.
  ;(danger ? box.querySelector("#app-confirm-cancel") : ok).focus()
  return true
}

function proceed(el) {
  const message = el.getAttribute("data-confirm")
  el.removeAttribute("data-confirm")
  try {
    el.click()
  } finally {
    el.setAttribute("data-confirm", message)
  }
}

window.addEventListener("phoenix.link.click", event => {
  const el = event.target
  if (!(el instanceof Element) || !el.hasAttribute("data-confirm")) return
  // Without a dialog (an old browser), fall through to window.confirm.
  if (!open(el)) return

  event.stopPropagation()
  event.preventDefault()
}, true)

// A click on the dimmed backdrop (outside the panel) closes it, like Cancel.
document.addEventListener("click", event => {
  const box = dialog()
  if (box && box.open && event.target === box) box.close("cancel")
})
