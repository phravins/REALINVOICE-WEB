# RealInvoice Cloud — back office

The web back office for RealInvoice. Billing desks running the RealInvoice
desktop app sync their invoices, customers and items up here, where an
administrator can see the whole business in one place.

Desks push their data to `POST /api/sync/ingest`, authenticated with a per-desk
API token issued from the back office; the screens update live as it arrives.

## Stack

| | |
|---|---|
| Framework | Phoenix 1.8 (LiveView) |
| Database | PostgreSQL |
| Components | [SaladUI](https://hexdocs.pm/salad_ui) on Tailwind CSS v4 |
| Auth | `mix phx.gen.auth` (email + password, magic-link sign-in) |

## Running it locally

You need Elixir 1.17+, Erlang/OTP 25+, and a Postgres you can reach.

```sh
mix setup                       # deps, database, seed admin, assets
mix phx.server                  # http://localhost:4000
```

`mix setup` seeds one owner account:

```
admin@realinvoice.local / realinvoice-dev-password
```

Sign in with it at `/users/log-in`. There is no sign-up page — see below.

> **No `mix.lock` yet.** This stage was built in an environment that could not
> reach `repo.hex.pm`, so the lockfile was never generated. The first
> `mix deps.get` on a machine with Hex access will create one — commit it.

### Database configuration

`config/dev.exs` and `config/test.exs` default to `postgres`/`postgres` on
`localhost:5432`. Override per machine with the standard Postgres environment
variables rather than editing the files:

```sh
PGUSER=me PGPASSWORD=secret PGHOST=db.local mix phx.server
```

Production reads `DATABASE_URL` and `SECRET_KEY_BASE` at runtime
(`config/runtime.exs`). No production credentials live in this repo.

## Data model

Six tables mirror the desktop app's core data model, all under the
`RealinvoiceCloud.Billing` context:

| | |
|---|---|
| `customers` | name, GSTIN, place of supply, mobile |
| `items` | code, description, rate, tax rate, UOM |
| `invoices` | number, date, customer, subtotal, CGST/SGST/IGST, grand total, payment type, `created_by` |
| `invoice_lines` | item, quantity, rate, tax rate, line total |
| `credit_notes` | number, date, original invoice, reason, subtotal, CGST/SGST/IGST, grand total, `created_by` |
| `credit_note_lines` | item, quantity, rate, tax rate, line total |

Every row carries a `store_node_id` — the billing desk it came from. Two things
follow from that, and both are enforced by the schema:

  * **Invoice numbers are unique per desk, not globally.** Each desk numbers its
    own invoices, so they all start again at `RI-2026-0001`. Item codes work the
    same way.
  * **A desk's figures are stored, never recomputed.** The desk is the authority
    on what it charged a customer. The changesets check integrity (present,
    non-negative, not both CGST/SGST and IGST at once) but do not reimplement the
    GST arithmetic. Cross-checking the desk's maths is a sensible thing to add
    when ingest exists; silently "correcting" it is not.

Money is `Decimal` everywhere, never a float, and is displayed with Indian digit
grouping (`₹12,34,567.50`) by `RealinvoiceCloudWeb.Format`.

`invoices.customer_id` is nullable: a counter sale with no customer record is
ordinary at a billing desk, and rejecting those on ingest would lose real
invoices. Such an invoice shows as "Counter sale".

`created_by` is a plain label. The cloud has no knowledge of a desk's local
cashier accounts, so it stores whatever the desk sends rather than resolving it
to a user.

### Documents the office raises itself

Most rows here belong to a billing desk. The office can also raise its own
invoices (**Invoices → New invoice**), keep its own customer records
(**Customers → New customer**) and its own catalogue (**Items → New item**), for
a sale that did not go through a till.

Those are not desk rows and are never mixed up with them, because they carry
their own desk id — `CLOUD`:

  * **Numbering cannot collide.** `invoice_no` is unique *per desk*, so the
    office's series and a till's are independent by construction. The number is
    allocated inside the transaction that inserts the invoice, so two people
    saving at once cannot be handed the same one.
  * **Provenance stays visible.** The Node column says `CLOUD`; the dashboard's
    per-desk breakdown and the node filter treat it like any other desk.
  * **Only these figures are computed here.** `RealinvoiceCloud.Billing.Gst`
    totals the lines — per-line rounding, CGST + SGST within Tamil Nadu and IGST
    outside it, a counter sale billed where it stands. A *desk's* figures are
    still never recomputed.

A customer or item that came up from a till can be corrected here too, but that
desk owns the record: the next sync of it wins, and the form says so before you
type. Nothing in the back office deletes a billing record.

### How the forms keep the arithmetic right

Every figure on the invoice form comes from `Billing.Gst` as you type, and the
same function prices the lines again on save — so what is stored is exactly what
was on screen.

  * **Discount before tax.** A line's taxable value is `qty × rate` less its
    discount %, rounded once to the paisa; tax is then worked out on that.
  * **Tax rounded per line**, as the desks do, and CGST + SGST split so the two
    halves always add back to the tax exactly.
  * **The regime comes from a list, not a typo.** Place of supply is picked from
    India's states and union territories (`Billing.IndianStates`, by GST state
    code). Typing a GSTIN fills it in from the GSTIN's first two digits, and the
    form says when the two differ rather than overwriting a deliberate choice.
  * **Due date from terms.** Due on receipt / Net 7–60 set the due date and follow
    the invoice date; typing a date yourself switches the terms to "Custom".
    An invoice cannot fall due before it was issued.
  * **Amount in words**, the Indian way (thousand / lakh / crore, then paise),
    from `RealinvoiceCloudWeb.Format.amount_in_words/1`.
  * Items are priced from the GST slabs (0, 0.25, 3, 5, 12, 18, 28 %), and both the
    item form and the Items list show the price a customer pays, worked out by the
    same per-line rule an invoice uses.

### Credit notes

A credit note corrects an invoice the desk has already issued. It is a separate
document, not an edit: invoices stay append-only, and what an invoice is worth
today is its grand total less the credit notes raised against it.

Three decisions are worth knowing, because the rest of the app depends on them:

  * **Its figures are stored positive.** A credit note subtracts because of what
    it is, not because its numbers are negative. Netting is subtraction at the
    point of use (`Billing.net_total/1`), so nothing depends on the desk having
    remembered to send a minus sign.
  * **It counts on its own date, not the invoice's.** An invoice from the 1st
    credited on the 14th reduces the 14th's takings. Dating it back would restate
    a day that has already been reported on, which is exactly what a credit note
    exists to avoid.
  * **It must name an invoice this server holds.** `original_invoice_id` is
    `NOT NULL` and ingest rejects a note whose invoice it cannot resolve. An
    unlinked credit note would sit in the database quietly netting nothing off
    anything, which is worse than a rejection the worker can retry.

The list and detail queries carry the aggregates as virtual fields
(`credit_note_count`, `credited_total`) via one left-joined subquery, so a page
of invoices costs one query rather than one per row. `Billing.net_total/1`,
`credited_total/1` and `credited?/1` read them.

Where this shows up in the UI: a **Credits** column and an **Any / Corrected /
Not corrected** filter on the Invoices list, a **Net after credits** line and the
notes themselves on an invoice's page, and a Dashboard whose revenue figures are
net, with "₹X billed less ₹Y credited" spelled out underneath so the netting is
visible rather than silent.

### Live updates

`Billing.create_invoice/1` and `create_credit_note/1` broadcast on
`"billing:invoices"`, and the invoice list, invoice detail page and dashboard
subscribe. Ingest calls those functions, so a synced invoice — or a credit note
against an invoice already on screen — appears without a refresh.

## Sample data

`mix run priv/repo/seeds.exs` creates 3 customers, 6 items, 13 invoices and 3
credit notes across two desks (`POS-01`, `POS-02`) and a spread of dates in the
current month. Two of the credit notes are dated today, so the dashboard's
"revenue today" is visibly net of them. It is deterministic — the same figures on every machine — and idempotent.
To rebuild it from scratch:

```sh
RESEED=1 mix run priv/repo/seeds.exs
```

That discards and regenerates the billing data only; staff accounts are left
alone. Outside dev and test the script creates the owner account only — it
requires `ADMIN_PASSWORD` rather than falling back to the development default,
never adds sample data, and refuses `RESEED`.

## Sync API

`POST /api/sync/ingest` is where a billing desk's sync worker pushes its data.

Every request must present the token of a desk registered under **Settings →
Nodes**. The token is hashed on the way in and looked up against active nodes
only; anything that does not resolve to one is a `401`. There is no fallback and
no way to sync without a token.

What is still deferred: **multi-tenancy**. Every registered node belongs to the
one account this server holds. The `nodes.tenant_id` column exists and is
indexed, but nothing populates or filters on it, so a token is scoped to a desk
and not yet to a tenant.

### Request

```
POST /api/sync/ingest
Authorization: Bearer <the desk's token>      (or: X-Api-Token: <token>)
Content-Type: application/json
```

```json
{
  "rows": [
    { "client_id": "c-9f2a", "type": "customer",
      "data": { "name": "Vaanavil Systems Pvt Ltd", "gstin": "33AABCV1234M1Z7",
                "place_of_supply": "Tamil Nadu", "mobile": "+91 98400 11223" } },

    { "client_id": "i-41b7", "type": "item",
      "data": { "item_code": "RK-42U-PRO", "description": "42U Server Rack Pro",
                "rate": "48500.00", "tax_rate": "18.00", "uom": "Nos" } },

    { "client_id": "v-77c1", "type": "invoice",
      "data": { "invoice_no": "RI-2026-0001", "date": "2026-09-13",
                "customer_client_id": "c-9f2a",
                "subtotal": "48500.00", "cgst": "4365.00", "sgst": "4365.00",
                "igst": "0.00", "grand_total": "57230.00",
                "payment_type": "UPI", "created_by": "Anitha R (till-1)",
                "lines": [ { "client_id": "l-1", "item_client_id": "i-41b7",
                             "qty": "1", "rate": "48500.00", "tax_rate": "18.00",
                             "line_total": "48500.00" } ] } },

    { "client_id": "cn-3d90", "type": "credit_note",
      "data": { "credit_note_no": "CN-2026-0001", "date": "2026-09-14",
                "original_invoice_client_id": "v-77c1",
                "reason": "Returned unopened",
                "subtotal": "48500.00", "cgst": "4365.00", "sgst": "4365.00",
                "igst": "0.00", "grand_total": "57230.00",
                "created_by": "Anitha R (till-1)",
                "lines": [ { "client_id": "cnl-1", "item_client_id": "i-41b7",
                             "qty": "1", "rate": "48500.00", "tax_rate": "18.00",
                             "line_total": "48500.00" } ] } }
  ]
}
```

  * `client_id` is the desk's own identifier for the row — any string, stable
    forever, never reused. **This is what makes ingest idempotent**: a retried
    batch finds what it already wrote instead of inserting it again.
  * `type` is one of `customer`, `item`, `invoice`, `invoice_line`,
    `credit_note`, `credit_note_line`.
  * Invoices name their customer with `customer_client_id`, and lines name their
    item with `item_client_id` — the desk's identifiers, which the server
    translates to its own primary keys. A desk never sends this server's ids.
  * Lines may be **nested** in the invoice's `lines` (above) or sent as their own
    `invoice_line` rows carrying `"invoice_client_id": "v-77c1"`. Both work; send
    whichever suits the worker. Credit note lines work the same way, nested or as
    `credit_note_line` rows carrying `"credit_note_client_id": "cn-3d90"`.
  * A credit note names the invoice it corrects with
    `original_invoice_client_id` — the invoice may be in the same batch (as
    above) or one this server already holds. A note whose invoice cannot be
    resolved is rejected, never stored unlinked.
  * Credit note figures are sent **positive**, exactly as the document reads. The
    server subtracts them where it reports; it does not expect a minus sign.
  * Rows may arrive in any order — the server processes customers and items
    first, then invoices, then their lines, then credit notes and theirs.
  * **The desk is whichever node's token authenticated the request.** There is no
    `store_node_id` in the payload — it comes from the node's name. A desk cannot
    claim to be another desk, and a `store_node_id` sent anyway is ignored (and
    logged, since it means a misconfiguration).
  * Money and quantities are strings, to survive the trip without a float
    rounding them.
  * Optional, and ignored if absent: an invoice may carry `due_date`,
    `reference_no` and `notes`, and a line may carry `discount` (a percentage —
    its `line_total` is still the desk's, net of it). A desk that sends none of
    these sends exactly what it always did.

### Response

Always `200` with a result per row, in the order sent — a batch is never all-or-
nothing, so the worker can tell exactly which rows to retry or report:

```json
{
  "batch": { "store_node_id": "POS-01", "received": 3, "accepted": 2, "rejected": 1 },
  "results": [
    { "client_id": "c-9f2a", "type": "customer", "status": "accepted",
      "action": "inserted", "id": 12 },
    { "client_id": "v-77c1", "type": "invoice", "status": "accepted",
      "action": "unchanged", "id": 7 },
    { "client_id": "i-41b7", "type": "item", "status": "rejected",
      "errors": { "rate": ["must be greater than or equal to 0"] } }
  ]
}
```

`action` is `inserted`, `updated` or `unchanged`. `unchanged` means the row was
already here — a successful retry, not a failure.

Other statuses: `401` when the token is missing, unknown, or belongs to a revoked
node — one identical response for all three, so the endpoint cannot be used to
probe which tokens exist. `422` when the batch itself cannot be read (`rows` not
a list, more than 1000 rows).

### Rules

  * **Idempotent, per desk.** Re-sending a batch changes nothing and reports the
    same ids. A row's identity is (node, `client_id`) — client ids are generated
    by a desk and are only unique within it, so two desks may use the same id for
    unrelated rows without colliding.
  * **Invoices and credit notes are append-only.** Once stored, neither is ever
    rewritten, whatever a later batch says — a re-sent one comes back
    `unchanged`, so a retried credit note cannot be counted twice. A desk that
    needs to correct an invoice issues a credit note; one that needs to correct a
    credit note issues another document, it does not amend the one already sent.
    Customers and items are upserted, last write wins.
  * **A row fails on its own.** Each unit is its own transaction, so one invalid
    row does not roll back the rest of the batch. An invoice and its lines are a
    single unit, as are a credit note and its lines: all of it lands or none of
    it does.

### Trying it

Register a desk under **Settings → Nodes**, copy the token it shows you, then:

```sh
curl -X POST http://localhost:4000/api/sync/ingest \
  -H 'Authorization: Bearer rin_the-token-you-copied' \
  -H 'Content-Type: application/json' \
  -d @batch.json
```

An accepted invoice appears in the Invoices list and moves the Dashboard totals
in any open browser immediately, with no refresh — `Billing.create_invoice/1`
broadcasts on `"billing:invoices"` and both LiveViews subscribe.

## Billing desks (nodes)

A node is a billing desk allowed to sync. Owners register them under **Settings →
Nodes**; staff accounts cannot see the page and the nav entry is hidden from them.

Registering a node issues a token and **shows it exactly once**. The server keeps
only its SHA-256, so there is no "show it again" — if the token is lost, register
the desk again. Revoking a node flips its status and its token stops working on
its very next request; the record and its history stay, and it can be reinstated
with the same token.

The list shows each desk's status and `last_seen_at`, which is updated on every
successful ingest request — that is the signal a per-desk health display is built
on.

### Why SHA-256 rather than bcrypt

Passwords get bcrypt because they are low-entropy and guessable, and the cost is
the defence. A node token is 32 bytes straight from the CSPRNG, so there is
nothing to guess. More practically, bcrypt salts every hash, so a bcrypt hash
cannot be looked up — authenticating a request would mean running bcrypt against
every active node in turn. SHA-256 makes it one indexed row read, which is what
this application's own `Accounts.UserToken` already does for session and
magic-link tokens.

## Accounts

This is an internal admin tool, so **public registration is disabled** — there
is no `/users/register` route and no self-service sign-up. Accounts are
provisioned by an operator:

```sh
ADMIN_EMAIL=ops@osworks.in ADMIN_PASSWORD='…' mix run priv/repo/seeds.exs
```

The seed script is idempotent: re-running it leaves an existing account alone
rather than resetting its password.

Users carry a `role` of `owner` or `staff`. Only `owner` means anything today —
every account can reach every screen — but the column exists from the first
migration so splitting permissions later is a code change rather than a data
migration.

Back-office accounts are entirely separate from the cashier logins on each
billing desk; the two never share credentials.

### Sign-in rate limiting

Failed password sign-ins are counted in `failed_login_attempts` over a sliding
15-minute window, with two independent limits:

| Scope | Limit | Stops |
|---|---|---|
| Email | 5 failures | working a password list against one known address |
| IP | 20 failures | spraying one password across many addresses from one machine |

Either limit refuses the attempt, and the check runs **before** the password is
verified — a correct password offered while blocked is still turned away, which
is the whole point. The login screen shows a distinct "Too many attempts"
message saying roughly how long is left, rather than the usual invalid-
credentials error.

A successful sign-in clears that email's failures, but never the IP's — otherwise
anyone holding one valid account could reset the per-IP limit between bursts.
Failures are recorded for addresses with no account too, so being blocked reveals
nothing about who has an account.

Every lockout and every attempt made *while* blocked is logged at warning level
under `[login-throttle]`, which is the signal worth alerting on: someone who has
forgotten their password stops, a script does not. The table keeps 24 hours of
history — longer than the counting window — so a run of lockouts can be read back
afterwards.

Limits are configurable:

```elixir
config :realinvoice_cloud, RealinvoiceCloud.Accounts.LoginThrottle,
  max_failures_per_email: 5,
  max_failures_per_ip: 20,
  window_minutes: 15,
  retention_hours: 24
```

> **Behind a proxy**, `conn.remote_ip` is the proxy's address and the per-IP limit
> would fire for everyone at once. Such a deployment needs `RemoteIp` configured
> with its *trusted* proxy ranges. `x-forwarded-for` is deliberately not read
> here — it is caller-supplied, so trusting it blindly would let an attacker
> defeat the per-IP limit with a header.

The emailed sign-in link is not rate limited by this: it proves control of the
mailbox rather than guessing a secret, and blocking it would lock out the person
trying to recover. *Requests* for those links are limited separately — at most
three per person in any 15 minutes, counted from the link tokens already issued
— so the form cannot be used to flood someone's inbox. The screen says the same
thing whether a link was sent, withheld, or the address has no account.

Signed-in users can change their own email and password at `/users/settings`.
Forgotten passwords are handled by the "email me a link" option on the login
page, which signs you in so you can set a new one.

## Profile and settings

**Profile** (`/profile`, also from the account menu) shows a banner generated for
each person, their photo, name and title, what they have raised in the back
office (net of credit notes), their recent activity and quick actions.

  * **The banner is never stored.** `RealinvoiceCloudWeb.Banner` draws an SVG
    mountain landscape from the user's id and a seed, so it is the same on every
    device; "Shuffle banner" bumps the seed. It is built from numbers only — no
    user text — which is why it is safe to inline.
  * **Photos** upload straight from the page (JPG, PNG or WebP, up to 2 MB) and
    replace the initials avatar everywhere, the top bar included. They are written
    under `RealinvoiceCloudWeb.Uploads.uploads_dir/0` — `priv/uploads` by
    default, which suits development and a single server. **A deployment that
    replaces its release on each deploy must point `:uploads_dir` at persistent
    storage**, or photos vanish on the next deploy. Photos are served to
    signed-in staff only; see [Security](#security).

**Settings** (`/settings?tab=…`) is split into Profile, Account & security,
Appearance (light / dark / system), Billing desks and About; each tab has its own
URL so it can be linked to.

## Security

What protects what, so a change can be checked against it. Each item has a test
in `test/realinvoice_cloud/security_test.exs` or
`test/realinvoice_cloud_web/security_test.exs` written as the attack itself.

  * **A desk can only write as itself.** Its token decides its node; the
    payload's `store_node_id`, `node_id` and any primary key are ignored — on
    the document *and* on every line nested inside it. An item is reached only
    through the desk's own `item_client_id`.
  * **Sync identity is ingest's alone.** Back-office create/update functions
    drop `node_id` and `client_id`, so no form can attach an office record to a
    desk's client id (the desk's next sync would overwrite it) or detach one.
  * **Uploads are checked and contained.** A photo must *be* a JPEG, PNG or WebP
    by its first bytes, and is stored under a random name with the extension of
    what it is. Uploads live outside `priv/static`, are served only to signed-in
    staff, and always with `nosniff` and `content-security-policy: default-src
    'none'; sandbox`.
  * **Content-Security-Policy on every page**
    (`RealinvoiceCloudWeb.Plugs.ContentSecurityPolicy`): scripts from this origin
    only, the one inline script admitted by a per-response nonce, no plugins, no
    framing, forms post only here. A new inline script needs
    `nonce={@csp_nonce}`; a third-party script or font needs the policy widened
    on purpose.
  * **Cookies.** The session and remember-me cookies are encrypted (they carry a
    working session token), `HttpOnly`, `SameSite=Lax`, and `Secure` in
    production.
  * **Logs** never carry passwords, sign-in tokens or a desk's rows (customer
    names, GSTINs, phone numbers) — see `:filter_parameters` in
    `config/config.exs` — and caller-supplied values in the sign-in logs have
    control characters stripped so they cannot forge log lines.
  * **Profiles count only the office's own records**, because `created_by` on a
    synced row is whatever the desk sent.

Before going live:

  * set `SECRET_KEY_BASE`, `PHX_HOST` and a strong `ADMIN_PASSWORD`;
  * use TLS to the database (`ssl: true` in `config/runtime.exs`) unless it is on
    the same host;
  * behind a reverse proxy, configure `RemoteIp` with the proxy's ranges (see
    [Sign-in rate limiting](#sign-in-rate-limiting)).

## Design

The palette is the OSWORKS house palette, shared conceptually with the Office
Console: a single rust accent (`#C1571F`) on warm cream and charcoal neutrals,
flat surfaces, hairline borders, small radii — no heavy boxed panels.

Every colour in the app is a design token, all of them defined in one block at
the top of `assets/css/app.css` for both light and dark. Re-skinning the app is
a change to that block and nothing else. Dark mode is a `.dark` class on
`<html>`, set before first paint by the inline script in `root.html.heex` and
toggled from the button in the top bar; the preference is remembered per
browser and defaults to the operating system setting.

## Layout of the code

```
lib/realinvoice_cloud/accounts/        auth context, user schema, tokens, login throttle
lib/realinvoice_cloud/billing.ex       queries, filters, dashboard figures, PubSub
lib/realinvoice_cloud/billing/         customer, item, invoice, invoice_line,
                                       credit_note, credit_note_line
lib/realinvoice_cloud/sync.ex          batch ingest: idempotency, per-row results
lib/realinvoice_cloud/nodes.ex         registering desks, authenticating tokens
lib/realinvoice_cloud/nodes/           the node schema
lib/realinvoice_cloud_web/components/
  layouts.ex                           app shell (sidebar + top bar) and auth shell
  core_components.ex                   only what SaladUI does not cover
  ../format.ex                         money, quantity and date formatting
lib/realinvoice_cloud_web/controllers/
  sync_ingest_controller.ex            POST /api/sync/ingest
lib/realinvoice_cloud_web/plugs/
  require_sync_token.ex                resolves a token to an active node
lib/realinvoice_cloud_web/live/
  dashboard_live.ex                    revenue net of credits, counts, revenue by desk
  invoice_live/                        invoice list (filters, live updates) and detail
  customer_live/                       customer list
  item_live/                           catalogue list
  node_live/                           registering and revoking billing desks
  settings_live.ex                     Settings → Account
  user_live/                           login, confirmation, email & password
priv/repo/seeds.exs                    owner account and sample billing data
```

## Common tasks

```sh
mix test          # full suite
mix precommit     # compile with warnings as errors, check deps, format, test
mix assets.build  # rebuild CSS and JS once
```
