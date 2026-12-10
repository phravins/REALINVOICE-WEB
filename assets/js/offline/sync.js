// Keeps this device's copy in step with the server, and sends the writes made
// offline. The server replays each one through the same rules the online
// pages use, so what it answers is the truth: an invoice's number and figures,
// a refusal and its reason, or a conflict with someone else's edit.

import * as store from "./store"

const JSON_HEADERS = {"accept": "application/json"}

export class SignedOut extends Error {}

async function call(path, options = {}) {
  const response = await fetch(path, {credentials: "same-origin", cache: "no-store", ...options})
  if (response.status === 401) throw new SignedOut("signed out")
  return response
}

// Who is signed in, and a CSRF token for writes. A different person than the
// one whose copy this is means the copy is not theirs to see: erase it first.
export async function session() {
  const started = store.currentGeneration()
  const response = await call("/app/offline/session", {headers: JSON_HEADERS})
  if (!response.ok) throw new Error(`session ${response.status}`)
  const s = await response.json()

  store.assertGeneration(started)
  const holder = await store.getMeta("user")
  if (holder && holder.email !== s.user.email) await store.wipe()

  await store.setMeta("user", s.user)
  await store.setMeta("company", s.company)
  await store.setMeta("csrf", s.csrf_token)
  return s
}

const keyOf = record => `id:${record.id}`

// Which store an operation's record lives in.
const TABLES = {customer: "customers", item: "items", invoice: "invoices", receipt: "receipts",
  vendor: "vendors", bill: "bills", payment: "vendor_payments"}
export const tableOf = kind => TABLES[kind.split(".")[0]]

// Arrive as changes since the cursor, with deletions.
const DELTA = ["customers", "items"]
// Arrive whole for the window the offline screens show, and replace what is held.
const WHOLE = ["invoices", "receipts", "vendors", "categories", "bills", "vendor_payments"]
const ALL = [...DELTA, ...WHOLE]

// Pulls what changed since the last pull. Customers and items arrive as
// changes (and deletions); invoices and receipts arrive whole for the window
// the offline screens show, so they replace what is held — except records
// made here and not yet sent.
export async function refresh() {
  await session()
  const started = store.currentGeneration()
  const since = (await store.getMeta("since")) || 0
  const response = await call(`/app/offline/snapshot?since=${since}`, {headers: JSON_HEADERS})
  if (!response.ok) throw new Error(`snapshot ${response.status}`)
  const snap = await response.json()

  store.assertGeneration(started)
  const held = {}
  for (const name of ALL) held[name] = await store.all(name)

  await store.batch([...ALL, "meta"], s => {
    for (const name of DELTA) {
      if (!snap[name]) continue
      if (snap.full) for (const r of held[name]) if (!r.local) s[name].delete(r.key)
      for (const r of snap[name]) s[name].put({...r, key: keyOf(r)})
      const gone = new Set(snap.deleted?.[name] || [])
      for (const r of held[name]) if (r.uid && gone.has(r.uid)) s[name].delete(r.key)
    }
    for (const name of WHOLE) {
      if (!snap[name]) continue
      for (const r of held[name]) if (!r.local) s[name].delete(r.key)
      for (const r of snap[name]) s[name].put({...r, key: keyOf(r)})
    }
    // A role that may no longer see a dataset no longer holds it.
    for (const name of ALL) {
      if (!(name in snap)) for (const r of held[name]) s[name].delete(r.key)
    }
    s.meta.put({k: "since", v: snap.next_since})
    s.meta.put({k: "synced_at", v: Date.now()})
  })
  return snap
}

// Sends the outbox, oldest first, and files each answer.
export async function flush() {
  const started = store.currentGeneration()
  const queued = (await store.all("outbox")).filter(op => op.status !== "conflict" && op.status !== "rejected")
  if (queued.length === 0) return {sent: 0}

  let token = await store.getMeta("csrf")
  if (!token) token = (await session()).csrf_token

  const ops = queued.slice(0, 100).map(op => ({
    op_id: op.op_id, kind: op.kind, payload: op.payload,
    base_updated_at: op.base_updated_at || null, force: !!op.force,
  }))

  const post = t => call("/app/offline/push", {
    method: "POST",
    headers: {...JSON_HEADERS, "content-type": "application/json", "x-csrf-token": t},
    body: JSON.stringify({ops}),
  })

  let response = await post(token)
  if (response.status === 403) response = await post((await session()).csrf_token)
  if (!response.ok) throw new Error(`push ${response.status}`)
  const {results} = await response.json()
  store.assertGeneration(started)

  const byOp = new Map(queued.map(op => [op.op_id, op]))
  await store.batch(["outbox", ...ALL], s => {
    for (const result of results) {
      const op = byOp.get(result.op_id)
      if (!op) continue
      const table = tableOf(op.kind)

      if (result.status === "applied") {
        s.outbox.delete(op.seq)
        if (op.local_key && op.local_key !== `id:${result.record?.id}`) s[table].delete(op.local_key)
        if (result.record) s[table].put({...result.record, key: keyOf(result.record)})
      } else {
        s.outbox.put({...op, status: result.status, errors: result.errors || null,
                      server: result.server || null})
      }
    }
  })
  return {sent: results.filter(r => r.status === "applied").length, results}
}

// What the offline screens show beside each record: is it waiting to be sent?
export async function pendingKeys() {
  return new Set((await store.all("outbox")).map(op => op.local_key).filter(Boolean))
}

// Runs a full exchange, quietly: send what is waiting, then take what changed.
// A signed-out answer erases the copy; anything else is a network problem and
// is simply tried again later.
export async function sync() {
  try {
    const sent = await flush()
    await refresh()
    return {ok: true, ...sent}
  } catch (error) {
    if (error instanceof store.Wiped) return {ok: false, wiped: true}
    if (error instanceof SignedOut) {
      await store.wipe()
      return {ok: false, signedOut: true}
    }
    return {ok: false, error}
  }
}
