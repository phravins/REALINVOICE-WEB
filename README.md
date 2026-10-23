# REALINVOICE — back office

A business invoice, purchase, collection and payment register for Indian small
businesses. It records sales invoices, purchase bills, customer receipts and
vendor payments. It tracks receivables and payables, shows the GST position,
and exports clean data for the accountant.

Billing desks running the RealInvoice desktop app sync their invoices,
customers and items up here. The back office sends company details, its own
customers and items, and payment status back down.

REALINVOICE is an **operational register, not full accounting**. Ledgers,
trial balance, P&L and balance sheet belong in TRANSACCT or the accountant's
own system.

## What it does (Version 1)

| Area | Screens |
|---|---|
| Setup | Settings → Company (GSTIN, PAN, state, bank), Numbering, Years & locking, Users & roles, Audit log, Backup |
| Sales | Invoices (Rule 46 tax invoice, PDF, cancel rather than delete), Receipts (allocated to invoices, printable voucher), Customers |
| Purchases | Purchase bills (lines by expense category, private attachments), Vendor payments (allocated to bills), Vendors, Expense categories |
| Catalogue | Items & services (HSN/SAC required on office items) |
| Insights | Dashboard: money billed, received and pending, vendors to pay, GST on sales and purchases, approximate GST payable, plus charts |
| | Reports: receivables and payables ageing; registers as CSV or ZIP |
| | GST: monthly position and GSTR-1 working papers |
| Desks | Billing desks: register, rotate credentials, require signing, revoke |

### Roles

| Role | Can |
|---|---|
| Owner | everything: settings, users, desks, period lock, cancellations, backup |
| Accountant | see every register and report, export, read the audit log. Cannot change documents |
| Billing staff | customers, items, sales invoices, customer receipts |
| Purchase staff | vendors, categories, purchase bills, vendor payments |

There is no self-service sign-up. The owner adds people under Settings → Users
& roles.

## Running it locally

You need Elixir 1.17+, Erlang/OTP 25+ and PostgreSQL.

On Windows, install Visual Studio Build Tools with the **Desktop development
with C++** workload, and run the first setup from **Developer PowerShell for
VS**. The `bcrypt_elixir` dependency needs `nmake`. Open the editor with
`scripts\windows\code.cmd` so the Elixir extension builds in that environment
too; otherwise it reports `"nmake" not found in the path` on `mix.exs`.

```sh
mix setup          # deps, database, seed owner and sample data, assets
mix phx.server     # http://localhost:4000
```

The seeded owner is `admin@realinvoice.local` / `realinvoice-dev-password`.
Override it with `ADMIN_EMAIL` and `ADMIN_PASSWORD`. Outside dev and test the
seed script requires `ADMIN_PASSWORD` instead of falling back to that default,
adds no sample data, and refuses `RESEED`.

The local database uses the standard `PGUSER`, `PGPASSWORD`, `PGHOST`,
`PGPORT` and `PGDATABASE` variables.

## Production configuration

| Variable | Purpose |
|---|---|
| `DATABASE_URL` | Postgres connection |
| `DATABASE_SSL=true`, `DATABASE_SSL_CA_FILE` | TLS to the database; verifies the server when a CA file is given |
| `SECRET_KEY_BASE` | signs and encrypts sessions (`mix phx.gen.secret`) |
| `PHX_HOST`, `PORT`, `PHX_SERVER=true` | endpoint |
| `SYNC_VAULT_KEY` | 32+ bytes; encrypts desk signing secrets. Derived from `SECRET_KEY_BASE` when unset |
| `PRIVATE_UPLOADS_DIR` | persistent directory for purchase-bill attachments, outside the release |
| `UPLOADS_DIR` | persistent directory for profile photos (served to signed-in staff only) |
| `INVOICE_PDF_BROWSER` | Chrome/Chromium/Edge used to render PDFs |
| `INVOICE_BUSINESS_*` | first-run defaults for the company profile only; Settings → Company takes over once saved |

Run behind HTTPS. Browsers are redirected with HSTS. The sync API refuses plain
HTTP outright. Behind a proxy, forward `X-Forwarded-Proto: https`.

## Security

- **Sessions.** The cookie is signed and encrypted, `HttpOnly`, `Secure` in
  production, and lasts 14 days.
- **Headers.** Every page has a Content-Security-Policy (no inline script, no
  framing) and a strict referrer policy.
- **Sign-in.** Password sign-ins are rate limited per email and per IP, and
  emailed sign-in links to three per person per 15 minutes (so the form cannot
  flood an inbox). The remember-me cookie is encrypted like the session.
  Deactivating a user ends their sessions immediately.
- **Authorisation.** Permissions are checked on every page, every write event,
  and again inside the domain code.
- **Audit trail.** Every office change, sign-in, export, backup, desk change and
  sync batch is recorded with who, what, when and from where.
- **Period lock.** Closed financial years and the "books locked up to" date make
  past office documents read-only.
- **Attachments.** Stored outside the web root under random names, checked by
  their bytes, and served only as downloads to permitted roles.
- **Profile photos.** Must be a JPEG, PNG or WebP by their bytes, stored under
  random names outside `priv/static`, and served only to signed-in staff with
  `nosniff` and a sandboxing CSP (`Plugs.ServeUploads`).
- **Office forms** cannot set a record's sync identity (`node_id`,
  `client_id`), so they cannot hijack or detach a desk's record.
- **Profiles** count only the office's own records; a desk controls
  `created_by` on the rows it sends.
- **CSV exports.** Neutralise spreadsheet formula injection.
- **Logs.** Filter passwords, tokens, signatures, tax identifiers and a desk's
  sync rows (customer names and phone numbers). Caller-supplied text in sign-in
  logs has control characters stripped, so it cannot forge log lines.

Each of these protections against a known attack has a test written as that
attack in `test/realinvoice_cloud/security_test.exs` or
`test/realinvoice_cloud_web/security_test.exs`.

### Desk sync

Desks authenticate with a per-desk API token, stored as a SHA-256 hash. Each
request is signed with HMAC-SHA256 using a per-desk signing secret, stored
AES-256-GCM encrypted. Requests include a timestamp and a single-use nonce, so a
captured request cannot be replayed or altered. Sync is rate limited per desk
and per IP, and credentials can be rotated with a 24-hour grace period. A desk
can only write as itself: its node id is stamped on every row and on every line
nested inside a document, and any primary key it sends is ignored.

The full contract for the desktop app is in
[`docs/SYNC_PROTOCOL.md`](docs/SYNC_PROTOCOL.md):

- `POST /api/sync/ingest` — desk to cloud
- `GET /api/sync/pull` — cloud to desk

Desks registered before signing existed run in **legacy** mode until the owner
switches them to **signed**.

## GST

- **Tax invoice.** Follows Rule 46: supplier and recipient GSTIN, state and
  code, place of supply, HSN/SAC, HSN-wise tax summary, reverse charge,
  round-off, signatory. It becomes a "Bill of supply" when nothing is taxed.
- **Numbering.** Office numbering runs per financial year (`RI/26-27/0001`, at
  most 16 characters) and is configurable under Settings → Numbering.
- **GST page.** Shows output GST (net of credit notes) against claimable input
  GST from purchase bills, and the approximate amount payable. It is an
  estimate, not a return.
- **GSTR-1 working papers.** B2B, B2CL, B2CS, credit notes, HSN (B2B/B2C) and
  documents issued, for the accountant. E-invoicing (IRN/QR) and e-way bills
  need GSTN/NIC credentials and are not generated.

## Backups

Settings → Backup downloads every business table as CSV, plus attachments, in
one ZIP. It never includes secrets. For restorable backups, run `pg_dump`
on a schedule and copy `PRIVATE_UPLOADS_DIR` alongside:

```sh
pg_dump --format=custom --file=realinvoice-$(date +%F).dump "$DATABASE_URL"
pg_restore --clean --dbname="$DATABASE_URL" realinvoice-YYYY-MM-DD.dump
```

## Code layout

See the "Where things live" section of [`AGENTS.md`](AGENTS.md). Each domain
has its own folder (`sales/`, `purchases/`, `gst/`, `connectivity/`,
`company/`, `audit/`, `exports/`, …), and module names match their paths.

Run `mix precommit` before committing: it compiles with warnings as errors,
formats the code and runs the tests.
