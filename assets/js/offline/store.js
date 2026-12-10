// This device's copy of what its signed-in user may see, and the writes made
// without a network that are waiting to be sent (see docs/OFFLINE.md).
//
// One IndexedDB database. Records are keyed "id:<server id>" once the server
// has them, or "local:<op id>" while they exist only here. Signing out deletes
// the whole database; so does a different person signing in on this browser.

const NAME = "realinvoice"
// Version 2 added the purchase stores; opening an older copy adds them and keeps
// what it held.
const VERSION = 2
export const RECORDS = ["customers", "items", "invoices", "receipts",
  "vendors", "categories", "bills", "vendor_payments"]

let opening = null

// Bumped by every wipe. A sync that started before a wipe checks it before it
// writes, so an answer arriving after sign-out cannot put data back.
let generation = 0
export const currentGeneration = () => generation
export class Wiped extends Error {}
export function assertGeneration(started) {
  if (started !== generation) throw new Wiped("the copy was erased while this was in flight")
}

export function open() {
  if (opening) return opening
  opening = new Promise((resolve, reject) => {
    const request = indexedDB.open(NAME, VERSION)
    request.onupgradeneeded = () => {
      const db = request.result
      for (const name of RECORDS) {
        if (!db.objectStoreNames.contains(name)) db.createObjectStore(name, {keyPath: "key"})
      }
      if (!db.objectStoreNames.contains("outbox")) db.createObjectStore("outbox", {keyPath: "seq", autoIncrement: true})
      if (!db.objectStoreNames.contains("meta")) db.createObjectStore("meta", {keyPath: "k"})
    }
    request.onsuccess = () => {
      const db = request.result
      // A database of the right version without these stores is damaged (or
      // was created by something else): start it again rather than fail on
      // every read.
      const missing = [...RECORDS, "outbox", "meta"].some(n => !db.objectStoreNames.contains(n))
      if (missing) {
        db.close()
        const reset = indexedDB.deleteDatabase(NAME)
        reset.onsuccess = reset.onerror = reset.onblocked = () => { opening = null; open().then(resolve, reject) }
        return
      }
      // Another tab deleting the database (signing out) must not be blocked
      // by this one holding it open.
      db.onversionchange = () => { db.close(); opening = null }
      resolve(db)
    }
    request.onerror = () => { opening = null; reject(request.error) }
  })
  return opening
}

function done(request) {
  return new Promise((resolve, reject) => {
    request.onsuccess = () => resolve(request.result)
    request.onerror = () => reject(request.error)
  })
}

async function store(name, mode = "readonly") {
  const db = await open()
  return db.transaction(name, mode).objectStore(name)
}

export async function all(name) { return done((await store(name)).getAll()) }
export async function get(name, key) { return done((await store(name)).get(key)) }
export async function put(name, value) { return done((await store(name, "readwrite")).put(value)) }
export async function remove(name, key) { return done((await store(name, "readwrite")).delete(key)) }

// Several writes that must land together, in one transaction.
export async function batch(names, fn) {
  const db = await open()
  const tx = db.transaction(names, "readwrite")
  const stores = Object.fromEntries(names.map(n => [n, tx.objectStore(n)]))
  fn(stores)
  return new Promise((resolve, reject) => {
    tx.oncomplete = () => resolve()
    tx.onerror = () => reject(tx.error)
    tx.onabort = () => reject(tx.error)
  })
}

export async function getMeta(k) { return (await get("meta", k))?.v }
export async function setMeta(k, v) { return put("meta", {k, v}) }

export async function outboxCount() {
  return done((await store("outbox")).count())
}

// Erases everything this app keeps on the device: the database and the
// offline shell's caches. Used at sign-out, when the session has ended, and
// when someone else signs in on this browser.
export async function wipe() {
  generation += 1
  if (opening) {
    try { (await opening).close() } catch (_e) { /* already closed */ }
    opening = null
  }
  await new Promise(resolve => {
    const request = indexedDB.deleteDatabase(NAME)
    request.onsuccess = request.onerror = request.onblocked = () => resolve()
  })
  if (self.caches) {
    for (const key of await caches.keys()) await caches.delete(key)
  }
}

export function newId() {
  return crypto.randomUUID ? crypto.randomUUID() :
    "10000000-1000-4000-8000-100000000000".replace(/[018]/g, c =>
      (c ^ (crypto.getRandomValues(new Uint8Array(1))[0] & (15 >> (c / 4)))).toString(16))
}
