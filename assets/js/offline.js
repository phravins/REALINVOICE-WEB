// The offline app (served at /offline by the service worker when there is no
// network; see docs/OFFLINE.md).
//
// It works from this device's copy of the business data and records every
// write in an outbox. Nothing here is final: the server replays each write
// through its own rules when the network returns, numbers invoices, reprices
// them, and may refuse one — those come back as "waiting to send" issues.
//
// Everything is drawn with DOM nodes and text nodes, never HTML strings, so a
// customer called "<img onerror=…>" is a customer with an odd name, not a script.

import * as store from "./offline/store"
import * as sync from "./offline/sync"
import {STATES, SLABS, UNITS, INVOICE_PAYMENT_TYPES, RECEIPT_MODES, VENDOR_PAYMENT_MODES, estimate,
  gstinShapeOk, money, today} from "./offline/gst"

const app = document.getElementById("offline-app")
const titleEl = document.getElementById("offline-title")
const countEl = document.getElementById("offline-count")
const statusEl = document.getElementById("offline-status")
const onlineLink = document.getElementById("offline-online-link")
const userEl = document.getElementById("offline-user")

// ---------------------------------------------------------------- tiny DOM kit

function h(tag, attrs = {}, ...children) {
  const el = document.createElement(tag)
  for (const [key, value] of Object.entries(attrs || {})) {
    if (value === null || value === undefined || value === false) continue
    if (key.startsWith("on")) el.addEventListener(key.slice(2), value)
    else if (key === "class") el.className = Array.isArray(value) ? value.filter(Boolean).join(" ") : value
    else if (key === "value") el.value = value
    else el.setAttribute(key, value === true ? "" : value)
  }
  for (const child of children.flat()) {
    if (child === null || child === undefined || child === false) continue
    el.append(child instanceof Node ? child : document.createTextNode(String(child)))
  }
  return el
}

// Full class names (hero-…), written out so Tailwind finds and builds them.
const icon = (name, cls = "size-4") => h("span", {class: [name, cls], "aria-hidden": "true"})
const tag = (text, color = "gray") => h("span", {class: `tag tag-${color}`}, text)

function field(label, control, {hint, error, id} = {}) {
  return h("div", {class: "field"},
    h("label", {class: "field-label", for: id}, label),
    control,
    hint && h("p", {class: "field-hint"}, hint),
    error && h("p", {class: "field-error"}, icon("hero-exclamation-circle", "size-3.5"), error))
}

function input(name, value, attrs = {}) {
  return h("input", {class: "input", id: `f-${name}`, name, value: value ?? "", ...attrs})
}

function select(name, options, value, attrs = {}) {
  return h("select", {class: "select", id: `f-${name}`, name, ...attrs},
    options.map(o => {
      const [v, label] = Array.isArray(o) ? o : [o, o]
      return h("option", {value: v, selected: String(v) === String(value ?? "")}, label)
    }))
}

function empty(iconName, title, text, action) {
  return h("div", {class: "empty"},
    h("div", {class: "empty-icon"}, icon(iconName)),
    h("div", {class: "empty-title"}, title),
    text && h("p", {class: "max-w-prose text-sm"}, text),
    action)
}

function viewbar(searchValue, onSearch, ...actions) {
  return h("div", {class: "viewbar-row"},
    h("label", {class: "search min-w-48 flex-1"},
      icon("hero-magnifying-glass"),
      h("input", {class: "input-sm", type: "search", "aria-label": "Search", placeholder: "Search",
        value: searchValue, oninput: e => onSearch(e.target.value)})),
    ...actions)
}

function table(headers, rows, emptyEl) {
  if (rows.length === 0) return emptyEl
  return h("div", {class: "dt-wrap"},
    h("table", {class: "dt"},
      h("thead", {}, h("tr", {}, headers.map(([label, cls]) => h("th", {class: cls}, label)))),
      h("tbody", {}, rows)))
}

function setTitle(text, count) {
  titleEl.textContent = text
  document.title = `${text} · Offline · RealInvoice`
  countEl.classList.toggle("hidden", count === undefined)
  countEl.textContent = count ?? ""
}

function go(hash) { location.hash = hash }

// ---------------------------------------------------------------- state

let user = null
let company = null
let search = ""

const can = action => !!user && user.can.includes(action)

async function records(name) {
  const rows = await store.all(name)
  return rows
}

const byName = (a, b) => String(a.name || a.item_code).localeCompare(String(b.name || b.item_code))
const matches = (record, ...fields) =>
  !search || fields.some(f => String(record[f] ?? "").toLowerCase().includes(search.toLowerCase()))

async function queue(kind, payload, localKey, extra = {}) {
  const op = {op_id: extra.op_id || store.newId(), kind, payload, local_key: localKey,
    status: "pending", created_at: Date.now(), ...extra}
  await store.put("outbox", op)
  trySync()
  return op
}

// ---------------------------------------------------------------- views

const views = {
  async customers() {
    const rows = (await records("customers")).filter(c => matches(c, "name", "mobile", "gstin")).sort(byName)
    const pending = await sync.pendingKeys()
    setTitle("Customers", rows.length)
    return [
      viewbar(search, s => { search = s; render() },
        can("manage_sales") && h("a", {class: "btn btn-primary btn-sm", href: "#/customers/new"},
          icon("hero-plus"), "New customer")),
      table([["Name"], ["Mobile"], ["GSTIN"], ["Place of supply"], ["", "cell-actions"]],
        rows.map(c => h("tr", {},
          h("td", {}, c.name, pending.has(c.key) && h("span", {class: "ml-2"}, tag("Waiting to send", "yellow"))),
          h("td", {class: "cell-id"}, c.mobile || "—"),
          h("td", {class: "cell-id"}, c.gstin || "Unregistered"),
          h("td", {}, c.place_of_supply || "—"),
          h("td", {class: "cell-actions"},
            can("manage_sales") && h("a", {class: "btn btn-ghost btn-xs", href: `#/customers/edit/${c.key}`}, "Edit")))),
        empty("hero-users", "No customers on this device", "They are copied here while you are online.")),
    ]
  },

  async "customers/new"() { return customerForm(null) },
  async "customers/edit"(key) { return customerForm(await store.get("customers", key)) },

  async items() {
    const rows = (await records("items")).filter(i => matches(i, "item_code", "description", "hsn_sac"))
      .sort((a, b) => String(a.item_code).localeCompare(String(b.item_code)))
    const pending = await sync.pendingKeys()
    setTitle("Items & services", rows.length)
    return [
      viewbar(search, s => { search = s; render() },
        can("manage_catalogue") && h("a", {class: "btn btn-primary btn-sm", href: "#/items/new"},
          icon("hero-plus"), "New item")),
      table([["Code"], ["Description"], ["HSN/SAC"], ["Rate", "num"], ["GST", "num"], ["", "cell-actions"]],
        rows.map(i => h("tr", {},
          h("td", {class: "cell-id"}, i.item_code, pending.has(i.key) && h("span", {class: "ml-2"}, tag("Waiting to send", "yellow"))),
          h("td", {}, i.description || "—"),
          h("td", {class: "cell-id"}, i.hsn_sac || "—"),
          h("td", {class: "num"}, money(i.rate)),
          h("td", {class: "num"}, `${Number(i.tax_rate)}%`),
          h("td", {class: "cell-actions"},
            can("manage_catalogue") && h("a", {class: "btn btn-ghost btn-xs", href: `#/items/edit/${i.key}`}, "Edit")))),
        empty("hero-cube", "No items on this device", "They are copied here while you are online.")),
    ]
  },

  async "items/new"() { return itemForm(null) },
  async "items/edit"(key) { return itemForm(await store.get("items", key)) },

  async invoices() {
    const rows = (await records("invoices")).filter(i => matches(i, "invoice_no", "customer_name"))
      .sort((a, b) => (a.local === b.local ? String(b.date).localeCompare(String(a.date)) : a.local ? -1 : 1))
    setTitle("Invoices", rows.length)
    return [
      viewbar(search, s => { search = s; render() },
        can("manage_sales") && h("a", {class: "btn btn-primary btn-sm", href: "#/invoices/new"},
          icon("hero-plus"), "New invoice")),
      table([["Number"], ["Date"], ["Customer"], ["Payment"], ["Total", "num"], ["Owed", "num"], ["Status"]],
        rows.map(i => h("tr", {},
          h("td", {class: "cell-id"}, i.local ? tag("Pending — numbered on sync", "yellow") : i.invoice_no),
          h("td", {}, i.date),
          h("td", {}, i.customer_name || "Walk-in"),
          h("td", {}, i.payment_type),
          h("td", {class: "num"}, i.local ? `≈ ${money(i.estimate.grand, true)}` : money(i.net_total ?? i.grand_total)),
          h("td", {class: "num"}, i.local ? "—" : money(i.outstanding)),
          h("td", {}, i.status === "cancelled" ? tag("Cancelled", "red") : i.local ? tag("Not sent", "yellow") : tag("Issued", "green")))),
        empty("hero-document-text", "No invoices on this device",
          "Invoices from the last 120 days, and any still owed, are copied here while you are online.")),
    ]
  },

  async "invoices/new"() { return invoiceForm() },

  async receipts() {
    const rows = (await records("receipts")).filter(r => matches(r, "number", "customer_name", "reference"))
      .sort((a, b) => (a.local === b.local ? String(b.date).localeCompare(String(a.date)) : a.local ? -1 : 1))
    setTitle("Receipts (money in)", rows.length)
    return [
      viewbar(search, s => { search = s; render() },
        can("manage_receipts") && h("a", {class: "btn btn-primary btn-sm", href: "#/receipts/new"},
          icon("hero-plus"), "New receipt")),
      table([["Number"], ["Date"], ["Customer"], ["Mode"], ["Amount", "num"], ["Status"]],
        rows.map(r => h("tr", {},
          h("td", {class: "cell-id"}, r.local ? tag("Pending — numbered on sync", "yellow") : r.number),
          h("td", {}, r.date),
          h("td", {}, r.customer_name),
          h("td", {}, r.mode),
          h("td", {class: "num"}, money(r.amount)),
          h("td", {}, r.status === "cancelled" ? tag("Cancelled", "red") : r.local ? tag("Not sent", "yellow") : tag("Recorded", "green")))),
        empty("hero-arrow-down-left", "No receipts on this device", "Receipts from the last 120 days are copied here while you are online.")),
    ]
  },

  async "receipts/new"() { return receiptForm() },

  async issues() {
    const ops = (await store.all("outbox")).sort((a, b) => a.seq - b.seq)
    setTitle("Waiting to send", ops.length)
    const label = {"vendor.create": "New vendor", "vendor.update": "Vendor edit",
      "bill.create": "New purchase bill", "payment.create": "New vendor payment",
      "customer.create": "New customer", "customer.update": "Customer edit",
      "item.create": "New item", "item.update": "Item edit", "invoice.create": "New invoice",
      "receipt.create": "New receipt"}

    const actions = op => {
      if (op.status === "conflict") {
        return [
          h("button", {class: "btn btn-xs", onclick: async () => {
            await store.put("outbox", {...op, status: "pending", force: true, server: null}); trySync(); render()
          }}, "Keep mine"),
          h("button", {class: "btn btn-ghost btn-xs", onclick: async () => {
            const table = sync.tableOf(op.kind)
            await store.remove("outbox", op.seq)
            if (op.server) await store.put(table, {...op.server, key: `id:${op.server.id}`})
            render()
          }}, "Use the server's"),
        ]
      }
      if (op.status === "rejected" || op.status === "waiting") {
        const table = sync.tableOf(op.kind)
        const editable = op.kind.endsWith(".create") && ["customers", "items", "vendors"].includes(table)
        return [
          editable && h("a", {class: "btn btn-xs", href: `#/${table}/edit/${op.local_key}`}, "Fix"),
          h("button", {class: "btn btn-xs", onclick: async () => {
            await store.put("outbox", {...op, status: "pending", errors: null}); trySync(); render()
          }}, "Try again"),
          h("button", {class: "btn btn-ghost btn-xs", onclick: async () => {
            await store.remove("outbox", op.seq)
            if (op.kind.endsWith(".create") && op.local_key) await store.remove(table, op.local_key)
            render()
          }}, "Discard"),
        ]
      }
      return []
    }

    const statusTag = op => ({
      pending: tag("Waiting for the network", "gray"),
      waiting: tag("Waiting for another change", "yellow"),
      conflict: tag("Changed on the server too", "orange"),
      rejected: tag("Not accepted", "red"),
    })[op.status] || tag(op.status)

    const describe = op => {
      const errors = op.errors ? Object.entries(op.errors).flatMap(([k, v]) =>
        (Array.isArray(v) ? v : [v]).map(m => (k === "base" ? String(m) : `${k.replace(/_/g, " ")} ${m}`))) : []
      return [op.summary || "", ...errors.map(e => h("div", {class: "text-xs neg"}, e))]
    }

    return [
      h("div", {class: "viewbar-row"},
        h("p", {class: "flex-1 text-sm text-ink-3"},
          "Everything made on this device that the server has not accepted yet. It is sent as soon as there is a network."),
        h("button", {class: "btn btn-sm", onclick: () => trySync(true)}, icon("hero-arrow-path"), "Send now")),
      table([["What"], ["Details"], ["State"], ["", "cell-actions"]],
        ops.map(op => h("tr", {},
          h("td", {}, label[op.kind] || op.kind),
          h("td", {}, describe(op)),
          h("td", {}, statusTag(op)),
          h("td", {class: "cell-actions"}, actions(op)))),
        empty("hero-check-circle", "Nothing waiting", "Everything made on this device has been sent.")),
    ]
  },
}

// ---------------------------------------------------------------- forms

function formShell(title, body, onSubmit, back, {wide = false} = {}) {
  const errorBox = h("div", {class: "callout callout-error hidden", role: "alert"})
  const form = h("form", {class: wide ? "max-w-5xl" : "max-w-2xl", novalidate: true, onsubmit: async e => {
    e.preventDefault()
    const data = Object.fromEntries(new FormData(form).entries())
    const problem = await onSubmit(data, form)
    if (problem) {
      errorBox.textContent = problem
      errorBox.classList.remove("hidden")
    } else {
      go(back)
    }
  }},
  errorBox, body,
  h("div", {class: "form-actions"},
    h("a", {class: "btn", href: back}, "Cancel"),
    h("button", {class: "btn btn-primary", type: "submit"}, "Save on this device")))
  setTitle(title)
  return [h("p", {class: "mb-4 text-sm text-ink-3"},
    "Saved here first and sent when the network returns. The server checks it again then."), form]
}

async function customerForm(record) {
  const c = record || {}
  const local = !record || record.local
  return formShell(record ? `Edit ${c.name}` : "New customer", [
    field("Name", input("name", c.name, {required: true, maxlength: 160}), {id: "f-name"}),
    h("div", {class: "grid gap-x-4 sm:grid-cols-2"},
      field("Mobile", input("mobile", c.mobile, {inputmode: "tel", maxlength: 20}), {id: "f-mobile"}),
      field("Email", input("email", c.email, {type: "email"}), {id: "f-email"}),
      field("GSTIN", input("gstin", c.gstin, {maxlength: 15, class: "input font-mono uppercase"}),
        {id: "f-gstin", hint: "Leave blank for an unregistered customer."}),
      field("Place of supply", select("place_of_supply", [["", "Choose a state"], ...STATES], c.place_of_supply),
        {id: "f-place_of_supply"}),
      field("Credit days", input("credit_days", c.credit_days, {type: "number", min: 0, max: 365}), {id: "f-credit_days"})),
    field("Billing address", h("textarea", {class: "textarea", id: "f-address", name: "address", rows: 3}, c.address || ""),
      {id: "f-address"}),
  ], async data => {
    if (!data.name.trim()) return "A customer needs a name."
    if (!gstinShapeOk(data.gstin)) return "That GSTIN is not the right shape (15 characters, e.g. 33AABCV1234M1ZG)."
    const payload = {
      name: data.name.trim(), mobile: data.mobile.trim() || null, email: data.email.trim() || null,
      gstin: data.gstin.trim().toUpperCase() || null, place_of_supply: data.place_of_supply || null,
      address: data.address.trim() || null, credit_days: data.credit_days === "" ? null : Number(data.credit_days),
    }

    if (local) {
      // Not on the server yet: the create waiting in the outbox carries the latest values.
      const key = record?.key || `local:${store.newId()}`
      const opId = key.slice("local:".length)
      await store.put("customers", {...c, ...payload, key, local: true, op_id: opId})
      const waiting = (await store.all("outbox")).find(op => op.op_id === opId)
      if (waiting) await store.put("outbox", {...waiting, payload, status: "pending", errors: null, summary: payload.name})
      else await queue("customer.create", payload, key, {op_id: opId, summary: payload.name})
    } else {
      await store.put("customers", {...c, ...payload})
      await queue("customer.update", {...payload, id: c.id}, c.key,
        {base_updated_at: c.updated_at, summary: payload.name})
    }
    return null
  }, "#/customers")
}

async function itemForm(record) {
  const i = record || {tax_rate: "18", uom: "Nos", kind: "goods"}
  const local = !record || record.local
  return formShell(record ? `Edit ${i.item_code}` : "New item", [
    h("div", {class: "grid gap-x-4 sm:grid-cols-2"},
      field("Item code", input("item_code", i.item_code, {required: true, maxlength: 60, class: "input font-mono"}), {id: "f-item_code"}),
      field("Kind", select("kind", [["goods", "Goods"], ["service", "Service"]], i.kind), {id: "f-kind"}),
      field("Rate (before GST)", input("rate", i.rate, {type: "number", min: 0, step: "0.01", required: true}), {id: "f-rate"}),
      field("GST rate", select("tax_rate", SLABS.map(s => [s, `${s}%`]), Number(i.tax_rate)), {id: "f-tax_rate"}),
      field("Unit", select("uom", UNITS, i.uom), {id: "f-uom"}),
      field("HSN / SAC", input("hsn_sac", i.hsn_sac, {inputmode: "numeric", maxlength: 8, class: "input font-mono"}),
        {id: "f-hsn_sac", hint: "4, 6 or 8 digits — a tax invoice must show it."})),
    field("Description", input("description", i.description, {maxlength: 255}), {id: "f-description"}),
  ], async data => {
    if (!data.item_code.trim()) return "An item needs a code."
    if (data.rate === "" || Number(data.rate) < 0) return "The rate must be zero or more."
    if (!/^[0-9]{4}([0-9]{2}){0,2}$/.test(data.hsn_sac.trim())) return "The HSN/SAC must be 4, 6 or 8 digits."
    const payload = {item_code: data.item_code.trim(), description: data.description.trim() || null,
      rate: data.rate, tax_rate: data.tax_rate, uom: data.uom, hsn_sac: data.hsn_sac.trim(), kind: data.kind}

    if (local) {
      const key = record?.key || `local:${store.newId()}`
      const opId = key.slice("local:".length)
      await store.put("items", {...i, ...payload, key, local: true, op_id: opId})
      const waiting = (await store.all("outbox")).find(op => op.op_id === opId)
      if (waiting) await store.put("outbox", {...waiting, payload, status: "pending", errors: null, summary: payload.item_code})
      else await queue("item.create", payload, key, {op_id: opId, summary: payload.item_code})
    } else {
      await store.put("items", {...i, ...payload})
      await queue("item.update", {...payload, id: i.id}, i.key, {base_updated_at: i.updated_at, summary: payload.item_code})
    }
    return null
  }, "#/items")
}

// A record is named by its server id once it has one, otherwise by the
// operation that created it here — the server resolves that among this
// user's own operations.
const ref = (record, name) => record.local ? {[`${name}_ref`]: record.op_id} : {[`${name}_id`]: record.id}

async function invoiceForm() {
  const customers = (await records("customers")).sort(byName)
  const items = (await records("items")).sort((a, b) => String(a.item_code).localeCompare(String(b.item_code)))
  const lines = [{item: "", qty: "1", rate: "", tax_rate: "", discount: "0"}]
  const totalsBox = h("div", {class: "card mt-4"})
  const linesBody = h("div")
  let customerKey = ""

  const customerOf = () => customers.find(c => c.key === customerKey)

  const drawTotals = () => {
    const e = estimate(lines.filter(l => l.item), customerOf()?.place_of_supply, company?.home_state)
    const row = (label, value, strong) => h("div", {class: "flex justify-between py-1 text-sm"},
      h("span", {class: strong ? "font-semibold" : "text-ink-3"}, label),
      h("span", {class: ["num", strong && "font-semibold"]}, money(value, true)))
    totalsBox.replaceChildren(
      h("div", {class: "card-head"}, "Estimate", h("span", {class: "text-xs font-normal text-ink-3"},
        "The server works out the final figures when it arrives")),
      h("div", {class: "px-3 py-2"},
        row("Taxable value", e.subtotal),
        e.igst ? row("IGST", e.igst) : [row("CGST", e.cgst), row("SGST", e.sgst)],
        e.roundOff ? row("Round off", e.roundOff) : null,
        row("Total", e.grand, true)))
    return e
  }

  // One row per line on a wide screen; stacked, each field labelled, on a phone.
  const GRID = "grid grid-cols-2 gap-2 sm:grid-cols-[minmax(0,1fr)_88px_120px_100px_84px_36px] sm:items-center"
  const cell = (label, control, cls = "") =>
    h("label", {class: ["flex flex-col gap-1", cls]}, h("span", {class: "text-xs text-ink-3 sm:sr-only"}, label), control)

  const drawLines = () => {
    linesBody.replaceChildren(...lines.map((line, n) => {
      const update = (key, value) => { line[key] = value; drawTotals() }
      return h("div", {class: [GRID, "border-b border-line py-2"]},
        cell("Item", select(`line-item-${n}`, [["", "Choose an item"], ...items.map(i => [i.key, `${i.item_code} — ${i.description || ""}`])], line.item,
          {class: "select input-sm w-full", onchange: e => {
            const item = items.find(i => i.key === e.target.value)
            line.item = e.target.value
            if (item) { line.rate = String(item.rate); line.tax_rate = String(Number(item.tax_rate)) }
            drawLines()
          }}), "col-span-2 sm:col-span-1"),
        cell("Qty", h("input", {class: "input input-sm num w-full", type: "number", min: "0", step: "0.001", value: line.qty,
          "aria-label": "Quantity", oninput: e => update("qty", e.target.value)})),
        cell("Rate", h("input", {class: "input input-sm num w-full", type: "number", min: "0", step: "0.01", value: line.rate,
          "aria-label": "Rate", oninput: e => update("rate", e.target.value)})),
        cell("GST", select(`line-gst-${n}`, SLABS.map(s => [s, `${s}%`]), line.tax_rate,
          {class: "select input-sm w-full", "aria-label": "GST rate", onchange: e => update("tax_rate", e.target.value)})),
        cell("Disc %", h("input", {class: "input input-sm num w-full", type: "number", min: "0", max: "100", step: "0.01",
          value: line.discount, "aria-label": "Discount %", oninput: e => update("discount", e.target.value)})),
        h("div", {class: "flex items-end justify-end sm:items-center"}, lines.length > 1 && h("button", {type: "button",
          class: "btn btn-ghost btn-icon", "aria-label": "Remove line", onclick: () => { lines.splice(n, 1); drawLines() }},
          icon("hero-x-mark"))))
    }))
    drawTotals()
  }
  drawLines()

  return formShell("New invoice", [
    h("div", {class: "grid gap-x-4 sm:grid-cols-3"},
      field("Customer", select("customer", [["", "Walk-in (no customer)"], ...customers.map(c => [c.key, c.name])], "",
        {onchange: e => { customerKey = e.target.value; drawTotals() }}), {id: "f-customer"}),
      field("Date", input("date", today(), {type: "date"}), {id: "f-date"}),
      field("Payment", select("payment_type", INVOICE_PAYMENT_TYPES, "Cash"), {id: "f-payment_type"})),
    h("div", {class: "mt-2 border-t border-line"},
      h("div", {class: "hidden grid-cols-[minmax(0,1fr)_88px_120px_100px_84px_36px] gap-2 border-b border-line py-2 text-xs font-medium text-ink-3 sm:grid"},
        ["Item", "Qty", "Rate", "GST", "Disc %", ""].map(t => h("span", {}, t))),
      linesBody),
    h("button", {type: "button", class: "btn btn-sm mt-2", onclick: () => {
      lines.push({item: "", qty: "1", rate: "", tax_rate: "18", discount: "0"}); drawLines()
    }}, icon("hero-plus"), "Add line"),
    totalsBox,
  ], async data => {
    const filled = lines.filter(l => l.item)
    if (filled.length === 0) return "An invoice needs at least one line with an item."
    if (filled.some(l => !(Number(l.qty) > 0))) return "Every line needs a quantity above zero."
    if (data.payment_type === "Credit" && !customerKey) return "A credit sale needs a customer."
    const customer = customerOf()
    const e = drawTotals()
    const key = `local:${store.newId()}`
    const opId = key.slice("local:".length)

    const payload = {
      date: data.date, payment_type: data.payment_type,
      ...(customer ? ref(customer, "customer") : {}),
      lines: filled.map(l => {
        const item = items.find(i => i.key === l.item)
        return {...ref(item, "item"), qty: l.qty, rate: l.rate, tax_rate: l.tax_rate, discount: l.discount || "0"}
      }),
    }
    await store.put("invoices", {key, local: true, op_id: opId, date: data.date,
      customer_name: customer?.name || null, payment_type: data.payment_type, estimate: e, status: "pending"})
    await queue("invoice.create", payload, key,
      {op_id: opId, summary: `${customer?.name || "Walk-in"} · ≈ ${money(e.grand, true)}`})
    return null
  }, "#/invoices", {wide: true})
}

async function receiptForm() {
  const customers = (await records("customers")).sort(byName)
  const invoices = await records("invoices")
  const allocBox = h("div")
  let customerKey = ""

  const drawAllocations = () => {
    const customer = customers.find(c => c.key === customerKey)
    const open = customer && !customer.local
      ? invoices.filter(i => !i.local && i.customer_id === customer.id && Number(i.outstanding) > 0 && i.status === "issued")
      : []
    allocBox.replaceChildren(open.length === 0
      ? h("p", {class: "text-sm text-ink-3"}, customer ? "No open invoices on this device for this customer — the receipt is kept on account." : "")
      : h("div", {class: "dt-wrap"}, h("table", {class: "dt dt-compact"},
          h("thead", {}, h("tr", {}, h("th", {}, "Invoice"), h("th", {}, "Date"), h("th", {class: "num"}, "Owed"), h("th", {class: "num"}, "Apply"))),
          h("tbody", {}, open.map(i => h("tr", {},
            h("td", {class: "cell-id"}, i.invoice_no), h("td", {}, i.date), h("td", {class: "num"}, money(i.outstanding)),
            h("td", {class: "num"}, h("input", {class: "input input-sm num w-28", type: "number", min: "0", step: "0.01",
              max: i.outstanding, name: `alloc-${i.id}`, "aria-label": `Apply to ${i.invoice_no}`}))))))))
  }

  return formShell("New receipt", [
    h("div", {class: "grid gap-x-4 sm:grid-cols-2"},
      field("Customer", select("customer", [["", "Choose a customer"], ...customers.map(c => [c.key, c.name])], "",
        {onchange: e => { customerKey = e.target.value; drawAllocations() }}), {id: "f-customer"}),
      field("Date", input("date", today(), {type: "date"}), {id: "f-date"}),
      field("Mode", select("mode", RECEIPT_MODES, "Cash"), {id: "f-mode"}),
      field("Amount", input("amount", "", {type: "number", min: "0.01", step: "0.01"}), {id: "f-amount"}),
      field("Reference", input("reference", "", {maxlength: 80}), {id: "f-reference", hint: "UTR, cheque number…"})),
    h("h2", {class: "section-title mt-2"}, "Apply to invoices"),
    allocBox,
  ], async data => {
    const customer = customers.find(c => c.key === customerKey)
    if (!customer) return "Choose who paid."
    if (!(Number(data.amount) > 0)) return "The amount must be above zero."
    const allocations = Object.entries(data)
      .filter(([k, v]) => k.startsWith("alloc-") && Number(v) > 0)
      .map(([k, v]) => ({invoice_id: Number(k.slice(6)), amount: v}))
    const applied = allocations.reduce((a, x) => a + Number(x.amount), 0)
    if (applied > Number(data.amount) + 0.001) return "More is applied to invoices than was received."
    const key = `local:${store.newId()}`
    const opId = key.slice("local:".length)
    const payload = {...ref(customer, "customer"), date: data.date, mode: data.mode, amount: data.amount,
      reference: data.reference || null, allocations}
    await store.put("receipts", {key, local: true, op_id: opId, date: data.date, customer_name: customer.name,
      mode: data.mode, amount: data.amount, status: "pending"})
    await queue("receipt.create", payload, key, {op_id: opId, summary: `${customer.name} · ${money(data.amount)}`})
    return null
  }, "#/receipts", {wide: true})
}

// ---------------------------------------------------------------- purchases

Object.assign(views, {
  async vendors() {
    const rows = (await records("vendors")).filter(v => matches(v, "name", "gstin", "phone")).sort(byName)
    const pending = await sync.pendingKeys()
    setTitle("Vendors", rows.length)
    return [
      viewbar(search, s => { search = s; render() },
        can("manage_purchases") && h("a", {class: "btn btn-primary btn-sm", href: "#/vendors/new"},
          icon("hero-plus"), "New vendor")),
      table([["Name"], ["GSTIN"], ["State"], ["Phone"], ["", "cell-actions"]],
        rows.map(v => h("tr", {},
          h("td", {}, v.name, pending.has(v.key) && h("span", {class: "ml-2"}, tag("Waiting to send", "yellow"))),
          h("td", {class: "cell-id"}, v.gstin || "Unregistered"),
          h("td", {}, v.state || "—"),
          h("td", {class: "cell-id"}, v.phone || "—"),
          h("td", {class: "cell-actions"},
            can("manage_purchases") && h("a", {class: "btn btn-ghost btn-xs", href: `#/vendors/edit/${v.key}`}, "Edit")))),
        empty("hero-building-storefront", "No vendors on this device", "They are copied here while you are online.")),
    ]
  },

  async "vendors/new"() { return vendorForm(null) },
  async "vendors/edit"(key) { return vendorForm(await store.get("vendors", key)) },

  async bills() {
    const rows = (await records("bills")).filter(b => matches(b, "reference", "bill_no", "vendor_name"))
      .sort((a, b) => (a.local === b.local ? String(b.bill_date).localeCompare(String(a.bill_date)) : a.local ? -1 : 1))
    setTitle("Purchase bills", rows.length)
    return [
      viewbar(search, s => { search = s; render() },
        can("manage_purchases") && h("a", {class: "btn btn-primary btn-sm", href: "#/bills/new"},
          icon("hero-plus"), "New bill")),
      table([["Reference"], ["Vendor's no."], ["Date"], ["Vendor"], ["Total", "num"], ["Owed", "num"], ["Status"]],
        rows.map(b => h("tr", {},
          h("td", {class: "cell-id"}, b.local ? tag("Reference given on sync", "yellow") : b.reference),
          h("td", {class: "cell-id"}, b.bill_no),
          h("td", {}, b.bill_date),
          h("td", {}, b.vendor_name),
          h("td", {class: "num"}, b.local ? `≈ ${money(b.estimate.grand, true)}` : money(b.grand_total)),
          h("td", {class: "num"}, b.local ? "—" : money(b.outstanding)),
          h("td", {}, b.status === "cancelled" ? tag("Cancelled", "red") : b.local ? tag("Not sent", "yellow")
            : Number(b.outstanding) > 0 ? tag("Open", "orange") : tag("Paid", "green")))),
        empty("hero-inbox-arrow-down", "No purchase bills on this device",
          "Bills from the last 120 days, and any still unpaid, are copied here while you are online.")),
    ]
  },

  async "bills/new"() { return billForm() },

  async payments() {
    const rows = (await records("vendor_payments")).filter(p => matches(p, "number", "vendor_name", "reference"))
      .sort((a, b) => (a.local === b.local ? String(b.date).localeCompare(String(a.date)) : a.local ? -1 : 1))
    setTitle("Payments (money out)", rows.length)
    return [
      viewbar(search, s => { search = s; render() },
        can("manage_purchases") && h("a", {class: "btn btn-primary btn-sm", href: "#/payments/new"},
          icon("hero-plus"), "New payment")),
      table([["Number"], ["Date"], ["Vendor"], ["Mode"], ["Amount", "num"], ["Status"]],
        rows.map(p => h("tr", {},
          h("td", {class: "cell-id"}, p.local ? tag("Pending — numbered on sync", "yellow") : p.number),
          h("td", {}, p.date),
          h("td", {}, p.vendor_name),
          h("td", {}, p.mode),
          h("td", {class: "num"}, money(p.amount)),
          h("td", {}, p.status === "cancelled" ? tag("Cancelled", "red") : p.local ? tag("Not sent", "yellow") : tag("Paid", "green")))),
        empty("hero-arrow-up-right", "No vendor payments on this device", "Payments from the last 120 days are copied here while you are online.")),
    ]
  },

  async "payments/new"() { return vendorPaymentForm() },
})

async function vendorForm(record) {
  const v = record || {payment_terms_days: 30}
  const local = !record || record.local
  return formShell(record ? `Edit ${v.name}` : "New vendor", [
    field("Name", input("name", v.name, {required: true, maxlength: 160}), {id: "f-name"}),
    h("div", {class: "grid gap-x-4 sm:grid-cols-2"},
      field("State", select("state", [["", "Choose a state"], ...STATES], v.state), {id: "f-state",
        hint: "Decides CGST + SGST or IGST on their bills."}),
      field("GSTIN", input("gstin", v.gstin, {maxlength: 15, class: "input font-mono uppercase"}),
        {id: "f-gstin", hint: "Leave blank for an unregistered vendor."}),
      field("Phone", input("phone", v.phone, {inputmode: "tel", maxlength: 20}), {id: "f-phone"}),
      field("Email", input("email", v.email, {type: "email"}), {id: "f-email"}),
      field("Payment terms (days)", input("payment_terms_days", v.payment_terms_days, {type: "number", min: 0, max: 365}),
        {id: "f-payment_terms_days"})),
    field("Address", h("textarea", {class: "textarea", id: "f-address", name: "address", rows: 3}, v.address || ""),
      {id: "f-address"}),
  ], async data => {
    if (!data.name.trim()) return "A vendor needs a name."
    if (!data.state) return "Choose the vendor's state."
    if (!gstinShapeOk(data.gstin)) return "That GSTIN is not the right shape (15 characters, e.g. 33AABCV1234M1ZG)."
    const payload = {
      name: data.name.trim(), state: data.state, gstin: data.gstin.trim().toUpperCase() || null,
      phone: data.phone.trim() || null, email: data.email.trim() || null, address: data.address.trim() || null,
      payment_terms_days: data.payment_terms_days === "" ? null : Number(data.payment_terms_days),
    }
    if (local) {
      const key = record?.key || `local:${store.newId()}`
      const opId = key.slice("local:".length)
      await store.put("vendors", {...v, ...payload, key, local: true, op_id: opId})
      const waiting = (await store.all("outbox")).find(op => op.op_id === opId)
      if (waiting) await store.put("outbox", {...waiting, payload, status: "pending", errors: null, summary: payload.name})
      else await queue("vendor.create", payload, key, {op_id: opId, summary: payload.name})
    } else {
      await store.put("vendors", {...v, ...payload})
      await queue("vendor.update", {...payload, id: v.id}, v.key, {base_updated_at: v.updated_at, summary: payload.name})
    }
    return null
  }, "#/vendors")
}

async function billForm() {
  const vendors = (await records("vendors")).filter(v => v.active !== false).sort(byName)
  const categories = (await records("categories")).filter(c => c.active !== false)
    .sort((a, b) => String(a.name).localeCompare(String(b.name)))
  const firstCategory = categories[0]
  const blank = () => ({category: firstCategory ? String(firstCategory.id) : "", description: "", hsn_sac: "",
    qty: "1", rate: "", tax_rate: firstCategory ? String(Number(firstCategory.default_tax_rate)) : "18"})
  const lines = [blank()]
  const linesBody = h("div")
  const totalsBox = h("div", {class: "card mt-4"})
  let vendorKey = ""

  const drawTotals = () => {
    const vendor = vendors.find(v => v.key === vendorKey)
    const e = estimate(lines.filter(l => l.description || Number(l.rate) > 0), vendor?.state, company?.home_state)
    const row = (label, value, strong) => h("div", {class: "flex justify-between py-1 text-sm"},
      h("span", {class: strong ? "font-semibold" : "text-ink-3"}, label),
      h("span", {class: ["num", strong && "font-semibold"]}, money(value, true)))
    totalsBox.replaceChildren(
      h("div", {class: "card-head"}, "Estimate", h("span", {class: "text-xs font-normal text-ink-3"},
        "The server works out the final figures when it arrives")),
      h("div", {class: "px-3 py-2"},
        row("Taxable value", e.subtotal),
        e.igst ? row("IGST", e.igst) : [row("CGST", e.cgst), row("SGST", e.sgst)],
        e.roundOff ? row("Round off", e.roundOff) : null,
        row("Total", e.grand, true)))
    return e
  }

  const GRID = "grid grid-cols-2 gap-2 sm:grid-cols-[150px_minmax(0,1fr)_88px_72px_110px_92px_36px] sm:items-center"
  const cell = (label, control, cls = "") =>
    h("label", {class: ["flex flex-col gap-1", cls]}, h("span", {class: "text-xs text-ink-3 sm:sr-only"}, label), control)

  const drawLines = () => {
    linesBody.replaceChildren(...lines.map((line, n) => {
      const update = (key, value) => { line[key] = value; drawTotals() }
      return h("div", {class: [GRID, "border-b border-line py-2"]},
        cell("Category", select(`bill-cat-${n}`, categories.map(c => [String(c.id), c.name]), line.category,
          {class: "select input-sm w-full", onchange: e => {
            const c = categories.find(x => String(x.id) === e.target.value)
            line.category = e.target.value
            if (c) line.tax_rate = String(Number(c.default_tax_rate))
            drawLines()
          }}), "col-span-2 sm:col-span-1"),
        cell("Description", h("input", {class: "input input-sm w-full", value: line.description, maxlength: 255,
          "aria-label": "Description", oninput: e => update("description", e.target.value)}), "col-span-2 sm:col-span-1"),
        cell("HSN/SAC", h("input", {class: "input input-sm w-full font-mono", value: line.hsn_sac, maxlength: 8,
          inputmode: "numeric", "aria-label": "HSN/SAC", oninput: e => update("hsn_sac", e.target.value)})),
        cell("Qty", h("input", {class: "input input-sm num w-full", type: "number", min: "0", step: "0.001", value: line.qty,
          "aria-label": "Quantity", oninput: e => update("qty", e.target.value)})),
        cell("Rate", h("input", {class: "input input-sm num w-full", type: "number", min: "0", step: "0.01", value: line.rate,
          "aria-label": "Rate", oninput: e => update("rate", e.target.value)})),
        cell("GST", select(`bill-gst-${n}`, SLABS.map(s => [s, `${s}%`]), line.tax_rate,
          {class: "select input-sm w-full", "aria-label": "GST rate", onchange: e => update("tax_rate", e.target.value)})),
        h("div", {class: "flex items-end justify-end sm:items-center"}, lines.length > 1 && h("button", {type: "button",
          class: "btn btn-ghost btn-icon", "aria-label": "Remove line", onclick: () => { lines.splice(n, 1); drawLines() }},
          icon("hero-x-mark"))))
    }))
    drawTotals()
  }
  drawLines()

  return formShell("New purchase bill", [
    h("div", {class: "grid gap-x-4 sm:grid-cols-4"},
      field("Vendor", select("vendor", [["", "Choose a vendor"], ...vendors.map(v => [v.key, v.name])], "",
        {onchange: e => { vendorKey = e.target.value; drawTotals() }}), {id: "f-vendor"}),
      field("Vendor's bill no.", input("bill_no", "", {maxlength: 60}), {id: "f-bill_no"}),
      field("Bill date", input("bill_date", today(), {type: "date"}), {id: "f-bill_date"}),
      field("Due date", input("due_date", "", {type: "date"}), {id: "f-due_date"})),
    h("div", {class: "mt-2 border-t border-line"},
      h("div", {class: "hidden grid-cols-[150px_minmax(0,1fr)_88px_72px_110px_92px_36px] gap-2 border-b border-line py-2 text-xs font-medium text-ink-3 sm:grid"},
        ["Category", "Description", "HSN/SAC", "Qty", "Rate", "GST", ""].map(t => h("span", {}, t))),
      linesBody),
    h("button", {type: "button", class: "btn btn-sm mt-2", onclick: () => { lines.push(blank()); drawLines() }},
      icon("hero-plus"), "Add line"),
    totalsBox,
  ], async data => {
    const vendor = vendors.find(v => v.key === vendorKey)
    if (!vendor) return "Choose the vendor."
    if (!data.bill_no.trim()) return "Enter the vendor's bill number."
    const filled = lines.filter(l => l.description.trim())
    if (filled.length === 0) return "A bill needs at least one line with a description."
    if (filled.some(l => !(Number(l.qty) > 0))) return "Every line needs a quantity above zero."
    if (filled.some(l => l.hsn_sac && !/^[0-9]{4}([0-9]{2}){0,2}$/.test(l.hsn_sac.trim()))) return "An HSN/SAC must be 4, 6 or 8 digits."
    const e = drawTotals()
    const key = `local:${store.newId()}`
    const opId = key.slice("local:".length)
    const payload = {
      ...ref(vendor, "vendor"), bill_no: data.bill_no.trim(), bill_date: data.bill_date, due_date: data.due_date || null,
      lines: filled.map(l => ({category_id: Number(l.category), description: l.description.trim(),
        hsn_sac: l.hsn_sac.trim() || null, qty: l.qty, rate: l.rate || "0", tax_rate: l.tax_rate})),
    }
    await store.put("bills", {key, local: true, op_id: opId, bill_no: payload.bill_no, bill_date: data.bill_date,
      vendor_name: vendor.name, estimate: e, status: "pending"})
    await queue("bill.create", payload, key, {op_id: opId, summary: `${vendor.name} · ${payload.bill_no} · ≈ ${money(e.grand, true)}`})
    return null
  }, "#/bills", {wide: true})
}

async function vendorPaymentForm() {
  const vendors = (await records("vendors")).sort(byName)
  const bills = await records("bills")
  const allocBox = h("div")
  let vendorKey = ""

  const drawAllocations = () => {
    const vendor = vendors.find(v => v.key === vendorKey)
    const open = vendor && !vendor.local
      ? bills.filter(b => !b.local && b.vendor_id === vendor.id && Number(b.outstanding) > 0 && b.status === "open")
      : []
    allocBox.replaceChildren(open.length === 0
      ? h("p", {class: "text-sm text-ink-3"}, vendor ? "No unpaid bills on this device for this vendor — the payment is kept on account." : "")
      : h("div", {class: "dt-wrap"}, h("table", {class: "dt dt-compact"},
          h("thead", {}, h("tr", {}, h("th", {}, "Bill"), h("th", {}, "Date"), h("th", {class: "num"}, "Owed"), h("th", {class: "num"}, "Pay"))),
          h("tbody", {}, open.map(b => h("tr", {},
            h("td", {class: "cell-id"}, `${b.reference} · ${b.bill_no}`), h("td", {}, b.bill_date),
            h("td", {class: "num"}, money(b.outstanding)),
            h("td", {class: "num"}, h("input", {class: "input input-sm num w-28", type: "number", min: "0", step: "0.01",
              max: b.outstanding, name: `alloc-${b.id}`, "aria-label": `Pay towards ${b.reference}`}))))))))
  }

  return formShell("New vendor payment", [
    h("div", {class: "grid gap-x-4 sm:grid-cols-2"},
      field("Vendor", select("vendor", [["", "Choose a vendor"], ...vendors.map(v => [v.key, v.name])], "",
        {onchange: e => { vendorKey = e.target.value; drawAllocations() }}), {id: "f-vendor"}),
      field("Date", input("date", today(), {type: "date"}), {id: "f-date"}),
      field("Mode", select("mode", VENDOR_PAYMENT_MODES, "Bank"), {id: "f-mode"}),
      field("Amount", input("amount", "", {type: "number", min: "0.01", step: "0.01"}), {id: "f-amount"}),
      field("Reference", input("reference", "", {maxlength: 80}), {id: "f-reference", hint: "UTR, cheque number…"})),
    h("h2", {class: "section-title mt-2"}, "Pay towards bills"),
    allocBox,
  ], async data => {
    const vendor = vendors.find(v => v.key === vendorKey)
    if (!vendor) return "Choose who was paid."
    if (!(Number(data.amount) > 0)) return "The amount must be above zero."
    const allocations = Object.entries(data)
      .filter(([k, v]) => k.startsWith("alloc-") && Number(v) > 0)
      .map(([k, v]) => ({bill_id: Number(k.slice(6)), amount: v}))
    const applied = allocations.reduce((a, x) => a + Number(x.amount), 0)
    if (applied > Number(data.amount) + 0.001) return "More is put towards bills than was paid."
    const key = `local:${store.newId()}`
    const opId = key.slice("local:".length)
    const payload = {...ref(vendor, "vendor"), date: data.date, mode: data.mode, amount: data.amount,
      reference: data.reference || null, allocations}
    await store.put("vendor_payments", {key, local: true, op_id: opId, date: data.date, vendor_name: vendor.name,
      mode: data.mode, amount: data.amount, status: "pending"})
    await queue("payment.create", payload, key, {op_id: opId, summary: `${vendor.name} · ${money(data.amount)}`})
    return null
  }, "#/payments", {wide: true})
}

// ---------------------------------------------------------------- routing

const SECTIONS = ["invoices", "receipts", "customers", "items", "bills", "payments", "vendors"]

// What each sidebar entry needs the role to be able to see.
const NAV_NEEDS = {invoices: "view_sales", receipts: "view_sales", customers: "view_sales",
  items: "view_catalogue", bills: "view_purchases", payments: "view_purchases", vendors: "view_purchases"}

const defaultSection = () =>
  can("view_sales") ? "invoices" : can("view_purchases") ? "bills" : can("view_catalogue") ? "items" : "issues"

function route() {
  let path = location.hash.replace(/^#\/?/, "")
  if (!path) {
    // Opened at a page's own address (the service worker answered for it):
    // show the matching offline screen.
    const [, first, second] = location.pathname.split("/")
    path = SECTIONS.includes(first) ? (second === "new" ? `${first}/new` : first) : defaultSection()
  }
  const [section, action, ...rest] = path.split("/")
  const name = action ? `${section}/${action}` : section
  return {section, name: views[name] ? name : section, arg: rest.join("/")}
}

async function render() {
  const {section, name, arg} = route()
  for (const a of document.querySelectorAll("[data-nav]")) {
    a.classList.toggle("is-active", a.dataset.nav === section)
    // A screen the role cannot see is not offered (the server never sent its data).
    const needs = NAV_NEEDS[a.dataset.nav]
    a.classList.toggle("hidden", !!user && !!needs && !can(needs))
  }
  document.getElementById("app-shell").classList.remove("sidebar-open")

  if (!user) {
    setTitle("RealInvoice")
    app.replaceChildren(empty("hero-cloud-arrow-down", "Nothing saved on this device yet",
      "Connect to the internet and sign in. RealInvoice then keeps a copy here, so you can keep billing when the network drops.",
      h("a", {class: "btn btn-primary", href: "/users/log-in"}, "Sign in")))
    return
  }

  const view = views[name] || views[defaultSection()]
  try {
    app.replaceChildren(...[await view(arg)].flat().filter(Boolean))
  } catch (error) {
    app.replaceChildren(empty("hero-exclamation-triangle", "This screen could not be opened", String(error)))
  }
  paintCounts()
}

async function paintCounts() {
  const n = await store.outboxCount()
  const pill = document.querySelector('[data-count="issues"]')
  if (pill) { pill.textContent = n; pill.classList.toggle("hidden", n === 0) }
  const synced = await store.getMeta("synced_at")
  const when = synced ? new Date(synced).toLocaleString() : "never"
  statusEl.textContent = navigator.onLine
    ? (n ? `Online — sending ${n} change${n === 1 ? "" : "s"}…` : `Online — up to date (copied ${when})`)
    : `Offline — ${n ? `${n} change${n === 1 ? "" : "s"} waiting to send; ` : ""}last copied ${when}`
  onlineLink.classList.toggle("hidden", !navigator.onLine)
}

// ---------------------------------------------------------------- syncing

let syncing = false
async function trySync(force = false) {
  if (syncing || (!navigator.onLine && !force)) return paintCounts()
  syncing = true
  try {
    const result = await sync.sync()
    if (result.signedOut) {
      user = null
      statusEl.textContent = "Signed out — sign in again to work offline."
    } else if (result.ok) {
      user = await store.getMeta("user")
      company = await store.getMeta("company")
    }
  } finally {
    syncing = false
  }
  // A form being filled in must not be redrawn under the person typing.
  if (!/\/(new|edit)/.test(location.hash)) render()
  else paintCounts()
}

async function start() {
  user = await store.getMeta("user")
  company = await store.getMeta("company")
  if (user) userEl.textContent = user.email

  window.addEventListener("hashchange", () => { search = ""; render() })
  window.addEventListener("online", () => trySync())
  window.addEventListener("offline", () => paintCounts())
  document.querySelector("[data-open-sidebar]")?.addEventListener("click", () =>
    document.getElementById("app-shell").classList.add("sidebar-open"))
  document.querySelector("[data-close-sidebar]")?.addEventListener("click", () =>
    document.getElementById("app-shell").classList.remove("sidebar-open"))
  document.getElementById("theme-toggle")?.addEventListener("click", e =>
    e.currentTarget.dispatchEvent(new CustomEvent("phx:set-theme", {bubbles: true})))

  if ("serviceWorker" in navigator) navigator.serviceWorker.register("/sw.js").catch(() => {})

  await render()
  setInterval(() => trySync(), 30000)
  trySync()
}

start()
