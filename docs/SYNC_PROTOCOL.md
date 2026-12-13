# RealInvoice desk ⇄ cloud sync protocol

This is the contract between a RealInvoice billing desk (the desktop app) and
the back office. It covers authentication, request signing, and two versions of
the data exchange:

* **v2, two-way** (`POST /api/sync/v2`, `POST /api/sync/v2/pull`) speaks the
  desktop app's own queue format and merge rule. Customers and items are
  shared by every desk and the office, so an entry on one reaches all of them.
  New desks should use v2.
* **v1** (`/api/sync/ingest`, `/api/sync/pull`) is the original typed format.
  It stays for desks already built against it.

## Transport

* **HTTPS only.** Production refuses plain HTTP with `403 https_required`. It
  does not redirect: by the time a redirect arrives, the credentials have
  already been sent in clear. Use TLS 1.2 or newer and verify the server
  certificate. Never disable verification.
* JSON bodies (`content-type: application/json`), UTF-8, at most 5 MB.

## Credentials

The owner registers each desk under **Billing desks** and is shown two values
once:

| | Example | Used for |
|---|---|---|
| API token | `rin_…` (43 chars after the prefix) | identifies the desk |
| Signing secret | `ris_…` | HMAC key for request signatures |

Store both in the OS credential store (Windows Credential Manager / macOS
Keychain), never in a plain config file or log. The server keeps only a
SHA-256 of the token and the secret encrypted, so neither can be shown again.
If they are lost, the owner rotates them.

**Rotation.** "Rotate credentials" issues a new pair. The old pair keeps
working for 24 hours (`previous_credentials_valid_until` in every pull
response), so a desk can switch over without missing a sync.

**Expiry and revocation.** A revoked or expired desk gets `401 unauthorized`
on its next request.

## Signing every request

Each request carries:

```
Authorization: Bearer <token>
X-RI-Timestamp: <unix seconds, UTC>
X-RI-Nonce: <16–64 chars of A–Z a–z 0–9 _ ->   (random, never reused)
X-RI-Signature: <lowercase hex HMAC-SHA256(signing_secret, canonical)>
```

The canonical string is six lines joined by `\n` (no trailing newline):

```
METHOD            e.g. POST
PATH              e.g. /api/sync/ingest
QUERY             raw query string without "?", or empty
TIMESTAMP         the X-RI-Timestamp value
NONCE             the X-RI-Nonce value
BODY_SHA256       lowercase hex SHA-256 of the exact body bytes sent ("" for GET)
```

The server rejects a request with `401` and one of these error codes:

* `stale_timestamp` — more than 300 seconds from server time. Keep the clock synced.
* `bad_nonce` — the nonce has the wrong shape.
* `replayed` — the nonce was already used.
* `bad_signature` — the HMAC does not match. Check that you hashed the exact bytes you sent.
* `signature_required` — a `signed` desk sent no signature.

### Worked example

```
token          = rin_EXAMPLE
signing_secret = ris_EXAMPLE
method         = POST
path           = /api/sync/ingest
query          = ""
timestamp      = 1791360000
nonce          = 7Yk2pQ9wZcV4mN1x
body           = {"rows":[]}

body_sha256 = sha256('{"rows":[]}') in hex
canonical   = "POST\n/api/sync/ingest\n\n1791360000\n7Yk2pQ9wZcV4mN1x\n" + body_sha256
signature   = hex(hmac_sha256("ris_EXAMPLE", canonical))
```

### Legacy desks

Desks registered before signing existed are marked **legacy**. Their unsigned
requests are still accepted, with an `X-RI-Warning` response header. Once the
desktop app is updated and holds a signing secret, the owner presses **Require
signing**, and from then on unsigned requests are refused. A legacy desk
receives its signing secret by having its credentials rotated.

## Limits

* At most 120 requests per minute per desk. The desktop polls every two seconds, a
  push and a pull each time (60 a minute even when idle), so this leaves it room to
  catch up a backlog page by page or answer a Sync Now.
* At most 30 failed authentications per minute per IP address.
* Exceeding either gives `429 rate_limited` with a `Retry-After` header in
  seconds. Back off for that long.

## Push: `POST /api/sync/ingest`

The body is `{"rows": [...]}`, with at most 1,000 rows. The row format and
ingest rules are in `RealinvoiceCloud.Connectivity.Ingest`:

* Rows are idempotent by `client_id`.
* Invoices and credit notes are append-only.
* The desk identity always comes from the credentials, never the payload.

The response is `200` with one result per row, so the desk knows exactly which
rows to retry.

## Pull: `GET /api/sync/pull?cursor=<c>&limit=<n>`

This returns changes the desk should apply, oldest first:

| `type` | `cloud_id` | `data` |
|---|---|---|
| `company` | profile id | legal/trade name, address, state, GSTIN, PAN, bank, UPI, invoice terms, books locked until |
| `customer` | customer id | customers the office created (name, GSTIN, PAN, place of supply, address, mobile, email, credit days) |
| `item` | item id | items the office created (code, description, HSN/SAC, kind, unit, rate, GST rate) |
| `payment_status` | invoice id | for **this desk's own** invoices: `invoice_client_id`, `invoice_no`, `net_total`, `received`, `outstanding` |
| `invoice_status` | invoice id | for **this desk's own** invoices the owner cancelled in the back office: `invoice_client_id`, `invoice_no`, `status` (`"cancelled"`), `cancelled_at`, `cancel_reason`. Mark the local copy cancelled. |

```json
{
  "desk": {"name": "POS-01", "status": "active", "signing_mode": "signed",
           "token_expires_at": null, "previous_credentials_valid_until": null},
  "changes": [{"type": "item", "cloud_id": 12, "updated_at": "…", "data": {…}}],
  "next_cursor": "eyJ0Ijo…",
  "has_more": false
}
```

* Start with no cursor.
* Store `next_cursor` once the page has been applied, and send it on the next pull.
* While `has_more` is true, pull again straight away.
* The cursor is opaque. A modified cursor gets `400 bad_cursor`.
* `limit` defaults to 500, which is also the maximum.

v1 never sends a desk another desk's customers, items or invoices. (v2 shares
customers and items; see below.)

## v2: two-way sync

Every node — each desk and this server — holds a copy of the shared records and
decides an incoming row by the same rule, ported from the desktop app
(`core/src/sync.rs`; here `RealinvoiceCloud.Connectivity.Merge`, tested against
the desktop's own cases).

### Identity and the clock

* Every synced row has a **`uid`**, a UUID shared by every copy of it on every
  node. It travels inside the payload.
* Every write carries a **stamp** `(updated_at_ms, origin_node)`. Stamps are
  compared time first, then by node name (byte order). Node names are unique,
  so every node picks the same winner. The office's origin is `CLOUD`.
* The server sets the origin to the authenticated desk's name. It never takes
  it from the body. A stamp more than 5 minutes ahead of the server's clock is
  pulled back to that limit, so a desk with a wrong clock cannot win every
  later edit.

### Record classes

| Class | Tables | Rule |
|---|---|---|
| Ledger | invoices, invoice_lines, credit_notes, credit_note_lines, payments, stock_movements, purchases, purchase_lines | Written once. A copy already held is a replay. Deletion is refused: correct with a credit note or adjustment. |
| Catalogue | customers, items, price_lists, item_prices, quotations, quotation_lines (and any table not listed as ledger) | The later stamp wins. An equal stamp is a replay. A deletion leaves a tombstone, so an older copy cannot bring the row back. |

### Who receives what

* **Customers and items** (and price lists and quotations) are shared. A change
  made by the office or any desk reaches every other desk.
* **Documents** (invoices, credit notes, payments, stock, purchases) stay with
  the desk that wrote them and the office. They are never sent to another desk.
* **Office cancellation** of a desk's invoice goes only to that desk, as an
  `invoice_cancellations` row.
* A desk is never sent its own change back.

### Push: `POST /api/sync/v2`

The body is the desktop's queue as it stands, with at most 500 rows:

```json
{
  "node_id": "POS-01",
  "sent_at": "2026-12-08T10:15:00+05:30",
  "rows": [
    {"id": 41, "table_name": "customers", "row_id": 7, "op": "insert",
     "recorded_at": "2026-12-08 10:14:58",
     "payload": {"uid": "…", "name": "…", "mobile": "…", "place_of_supply": "TN"}}
  ]
}
```

* `id` is the desk's queue id. A queue id already received is a `duplicate`, so
  a retried batch changes nothing.
* `row_id` is the row's id in the desk's own database. It is how a line names
  its invoice, or an invoice its customer, when the payload carries no
  `*_uid`. It is looked up only among rows **this** desk has pushed. This
  server's own ids are never read from a payload.
* `updated_at_ms` (on the row or in the payload) is the stamp time. Without it,
  `recorded_at` is read as local time at `sent_at`'s offset (IST if none).
* A payload without a `uid` (from a desk older than two-way sync) gets one
  derived from the desk, the table and `row_id`, so its retries agree.
* `place_of_supply` is the desktop's two-letter code (`TN`, `KA`). It is
  stored here as the state's name and sent back as the code.
* A desk sends only the fields it holds. Fields it does not send (an address,
  an HSN code) are left as they are.

**Documents arrive in parts.** The desktop queues an invoice's header and each
line as separate rows, and they may land in different batches. The header
waits as `pending` until its lines' `taxable_value`s (credit notes:
`line_total`s) add up to its `subtotal`, to the paisa per line. Then the whole
document is stored in one transaction, with the desk's GST figures exactly as
sent. A document also waits while its customer, original invoice or an item
has not reached the server. Sending the parent's uid beside its local id lets
the server resolve a record this desk received from elsewhere. The desktop
names it after the column (`customer_id_uid`, `item_id_uid`, `invoice_id_uid`,
`original_invoice_id_uid`, `credit_note_id_uid`); `customer_uid`-style names
are read too.

Tables the server does not model yet (payments, stock movements, purchases,
quotations, price lists) are kept as sent. The catalogue-class ones are relayed
to the other desks.

The response is always `200` for a batch, even when rows were refused,
because the desktop resends a whole batch on any other status and one bad row
must not block the rows behind it. Each row reports a status:

| `status` | Meaning |
|---|---|
| `applied` | Written here (and relayed, if shared). |
| `pending` | Part of a document still waiting for its other parts. |
| `duplicate` | Already held; nothing changed. |
| `kept` | This server holds a newer version; the incoming one lost. |
| `refused` | Not accepted; `detail` says why. The row is kept for the owner to see. |

```json
{"node": "POS-01", "received": 2, "counts": {"applied": 1, "pending": 1},
 "results": [{"id": 41, "table_name": "customers", "status": "applied", "detail": null}, …]}
```

A body that is not a batch gets `422 invalid_batch`. A server error is a `5xx`:
retry the same batch.

### Pull: `POST /api/sync/v2/pull`

Send `{"node_id": "POS-01", "cursor": <last applied server_seq>, "limit": <n>}`.
Start from cursor `0`. `limit` defaults to 200, and the maximum is 500.

```json
{
  "rows": [
    {"server_seq": 418, "table_name": "customers", "uid": "…", "op": "update",
     "updated_at_ms": 1765168498000, "origin_node": "CLOUD",
     "payload": {"uid": "…", "name": "…", "mobile": "…", "gstin": null,
                 "place_of_supply": "TN", "credit_limit": 5000.0}}
  ],
  "cursor": 418,
  "more": false
}
```

* Rows come oldest first. Each is the record as it stands now with its current
  stamp, so a page pulled twice merges to nothing.
* `op` is `update` for a record (apply as insert-or-update by `uid`), `delete`
  for a deletion (payload is only the `uid`), and `insert` for an
  `invoice_cancellations` event.
* Store `cursor` once the page is applied. While `more` is true, pull again.
* Sequence order is commit order, so a cursor never skips a change.
* A customer with no mobile number is not sent: the desktop cannot hold one.

Row payloads use the desktop's field names:

| `table_name` | `payload` |
|---|---|
| `customers` | uid, name, mobile, gstin, place_of_supply (code), credit_limit, address, email |
| `items` | uid, item_code, description, rate, tax_rate, uom, barcode, hsn_sac |
| `invoice_cancellations` | uid, invoice_uid, invoice_no, cancelled_at, reason |
| price lists, quotations | as the desk that wrote them sent them |

### Customers merged in the office

Desks each keep their own customer records, so one person can arrive twice under
one mobile. The owner merges them on the web (Customers → Possible duplicates,
`Sales.merge_customers/3`); nothing is merged automatically. A merge:

* moves the merged-away record's invoices and receipts to the kept one;
* records its uid in `customer_aliases`, so a desk that still names it (as
  `customer_id_uid`, or by its local id) lands its bills on the kept record;
* deletes it with a tombstone and journals the kept record, so every desk drops
  one and holds the other. A desk edit to the merged-away uid is answered
  `kept` ("merged in the office into …") and never brings it back.
* stamps the kept record strictly **after** the tombstone, and both after any
  stamp either record already carried (a desk's clock may run up to five
  minutes ahead);
* names the kept record in the tombstone: the pulled `delete` row's payload is
  `{"uid": …, "merged_into": <kept uid>}`. Taken from `customer_aliases`, so it
  names the current survivor even after a later merge.

The ordering matters because a desk has usually joined the two already. The
desktop app never rewrites a uid: when a second record arrives under a mobile it
holds, it files one uid as an alias of the other (`uid_aliases`). The tombstone
and the kept record then land on the same row there, in journal order. If the
kept record were the older of the two, the tombstone would win: a desk would
delete the customer the owner kept, or keep it (when its bills point at it) and
refuse every later office edit. With the kept record later, the desk ends with
one customer under the office's details and its bills still linked.

`merged_into` is what lets a desk tell a merge from a deletion. To a desk, a
deletion of either uid of one record deletes the record (clearing shared sample
data on one node has to clear it on the others). A tombstone that names a kept
uid which is the same record there only retires the merged-away uid: the row is
neither deleted nor re-made, and keeps its local id. Desks that predate this
field treat the tombstone as an ordinary deletion and recover through the later
kept record, which brings the customer back.

## Tested against the real desktop

`test/e2e/desk_sync` runs two billing desks built from the desktop app's own sync core
(its `main` branch) against this server, and checks both databases: signed push and
pull, series numbers, desk payments posted as receipts (once, however often a batch is
resent), the company profile, HSN codes, billing addresses, office invoices kept off the
desks, office cancellations and customer merges. CI runs it on every pull request; its
README says how to run it locally.
