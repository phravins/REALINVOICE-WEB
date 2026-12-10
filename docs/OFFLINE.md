# Working offline (PWA)

RealInvoice Web can be installed as an app (browser menu → *Install*, or *Add to
Home Screen* on a phone) and keeps working when the network drops. This document
is the contract for that mode: what is stored on the device, how writes made
offline reach the server, and the rules that keep it safe.

## What works offline

| Screen | Offline |
|---|---|
| Invoices | List (last 120 days plus every invoice still owed); **new invoice** |
| Receipts (money in) | List (last 120 days); **new receipt**, applied to invoices already on the server or kept on account |
| Customers | List and search; **new** and **edit** |
| Items & services | List and search; **new** and **edit** |
| Purchase bills | List (last 120 days plus every unpaid bill); **new bill** (lines by expense category) |
| Payments (money out) | List (last 120 days); **new payment**, put towards bills already on the server, or on account |
| Vendors | List and search; **new** and **edit** |
| Waiting to send | Everything made on this device the server has not accepted yet |

Each person sees only the screens their role can see: billing staff get sales and
items, purchase staff get purchases and items, the owner gets all of them.
Everything else (reports, GST, settings, attachments, cancelling) needs the network.

A purchase bill made offline gets its office reference (`PB/26-27/…`) on sync, and
a payment its number, the same way.

An invoice made offline is **Pending**: it has no number, and its totals are an
estimate. The server numbers it (the office's own series, `RI/26-27/…`) and
prices it again when it arrives — its figures are the ones the invoice keeps.
It cannot be printed until then.

## How it fits together

```
online:  LiveView pages ──(app.js: offline_bridge.js)──► keeps the device copy fresh
                                                         sends anything waiting
offline: any address ──(service worker)──► /offline shell ──(offline.js)──► IndexedDB
back online: outbox ──POST /app/offline/push──► Offline.apply_ops/2 ──► office context functions
```

* **Service worker** — `assets/js/sw.js`, built to `/sw.js` (scope `/`). Keeps
  `/offline` and the scripts, styles, fonts and icons it loads. Navigations are
  **network first**; only when there is no network does it answer with the
  shell. It never stores a signed-in page or an API answer.
* **Offline shell** — `GET /offline` (`Offline.OfflineController`). The app
  shell with an empty panel; holds no data, so it needs no login.
* **Device copy** — IndexedDB database `realinvoice`
  (`assets/js/offline/store.js`): `customers`, `items`, `invoices`, `receipts`,
  `outbox`, `meta`. Records are keyed `id:<server id>`, or `local:<op id>` while
  only on the device.
* **Sync** — `assets/js/offline/sync.js`: send the outbox, then pull changes. Runs
  after sign-in, on the `online` event, every 30 s in the shell and every 5 min
  in the online app.

## The API (`/app/offline/*`)

Session-authenticated and CSRF-protected, in its own `:app_api` pipeline. A
request without a signed-in, active user gets **401 JSON** (never a redirect);
the browser treats that as "signed out" and erases its copy. Every answer is
`Cache-Control: no-store`.

| Request | Answer |
|---|---|
| `GET /app/offline/session` | `user` (email, role, `can`: the actions the role allows), `company` (name, home state, GSTIN), `csrf_token`, `server_time_ms` |
| `GET /app/offline/snapshot?since=<ms>` | Changes since the cursor; `next_since` is the next cursor. `view_sales`: `customers` (changes) and `invoices`, `receipts` (whole window); `view_catalogue`: `items` (changes); `view_purchases`: `vendors`, `categories` (whole), `bills` (120 days + unpaid), `vendor_payments` (120 days). `deleted.customers` / `deleted.items` list uids deleted since the cursor. A block the role may not see is **absent**, and the browser drops what it held of it. |
| `POST /app/offline/push` | `{ops: [{op_id, kind, payload, base_updated_at?, force?}]}` (≤ 100, applied in order) → `{results: [{op_id, status, record \| errors \| server}]}` |

### Operations

| `kind` | Runs | Payload |
|---|---|---|
| `customer.create` | `Sales.create_customer/2` | name, mobile, email, gstin, pan, place_of_supply, address, credit_days |
| `customer.update` | `Sales.update_customer/3` | `id` or `ref`, plus the fields |
| `item.create` | `Catalogue.create_item/2` | item_code, description, rate, tax_rate, uom, hsn_sac, kind |
| `item.update` | `Catalogue.update_item/3` | `id` or `ref`, plus the fields |
| `invoice.create` | `Sales.create_manual_invoice/2` | `customer_id` or `customer_ref` (none = walk-in), date, payment_type, `lines: [{item_id \| item_ref, qty, rate, tax_rate, discount}]` |
| `receipt.create` | `Receipts.create_receipt/2` | `customer_id` or `customer_ref`, date, mode, amount, reference, `allocations: [{invoice_id \| invoice_ref, amount}]` |
| `vendor.create` | `Purchases.create_vendor/2` | name, state, gstin, pan, phone, email, address, payment_terms_days |
| `vendor.update` | `Purchases.update_vendor/3` | `id` or `ref`, plus the fields |
| `bill.create` | `Purchases.create_bill/2` | `vendor_id` or `vendor_ref`, bill_no, bill_date, due_date, notes, `lines: [{category_id, item_id?, description, hsn_sac, qty, rate, tax_rate}]` |
| `payment.create` | `Purchases.create_payment/2` | `vendor_id` or `vendor_ref`, date, mode, amount, reference, `allocations: [{bill_id \| bill_ref, amount}]` |

Because each operation runs the same context function as the online page, with
the signed-in user's `%Scope{}`, it is authorised, audited, checked against the
period lock, numbered and GST-priced exactly as an online write.

### Results

| `status` | Meaning |
|---|---|
| `applied` | Written. `record` is the server's copy (with the invoice's number); the browser replaces its local record with it. |
| `rejected` | Not written; `errors` says why (field messages, period lock, role). Corrected, it can be sent again. |
| `conflict` | An edit made from an old copy: the record changed on the server since. `server` is the current copy. The user keeps theirs (sent again with `force: true`) or takes the server's. |
| `waiting` | It names a record (`*_ref`) whose own operation has not been applied. |

A database error is a `5xx`; the browser tries again later.

### Rules

* **Idempotent.** An applied operation is recorded in `offline_ops`
  `(user_id, op_id)` **in the same transaction** as the write; sent again (a lost
  answer, a second tab), it returns the stored outcome and writes nothing.
* **References stay with their user.** `*_ref` resolves only among the same
  user's applied operations; another user's op id resolves to `waiting`.
* **Role filtering** happens on the server, twice: the snapshot includes only
  what the role may view, and each operation's context function authorises it.
  The offline screens also hide actions the role lacks.

## What is kept on the device, and when it is erased

The device holds the customers, items, invoices (120 days + owed) and receipts
(120 days) that the signed-in user's role may see, plus their unsent changes.

It is erased:

* **At sign-out.** The online app wipes IndexedDB and the shell cache before the
  request is sent (warning first if offline changes have not been sent), and the
  sign-out answer carries `Clear-Site-Data: "cache", "storage"` for browsers that
  honour it. (That header also resets the light/dark preference on this device.)
* **When the session has ended** — any 401 from the API.
* **When a different person signs in** on the same browser.

A sync that was already running when the copy was erased discards its answer
rather than writing it back (`store.assertGeneration`).

## Testing

* `test/realinvoice_cloud_web/controllers/offline_api_controller_test.exs` — the API.
* `test/realinvoice_cloud_web/security_test.exs`, "offline mode" — role leaks,
  cross-user references, and the shell carrying no data.
* End to end (Playwright, with `context.setOffline(true)`): sign in, go offline,
  create a customer and an invoice, come back online, check the invoice is
  numbered and listed online, sign out and check IndexedDB is gone.
