# RealInvoice desk ⇄ cloud sync protocol

This is the contract between a RealInvoice billing desk (the desktop app) and
the back office. It covers authentication, request signing, pushing data up
(`/api/sync/ingest`) and pulling changes down (`/api/sync/pull`).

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

* At most 60 requests per minute per desk.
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

A desk never receives another desk's customers, items or invoices.
