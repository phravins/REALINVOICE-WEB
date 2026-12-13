# Desk-sync check

Two real billing desks against this server, running. The desks are the desktop app's
own sync core (`realinvoice-core`, fetched from the desktop repository's `main` branch),
each with its own SQLite database, signed credentials and invoice series. `run.exs`
drives them step by step, makes the office's writes through the same context functions
the pages use, and reads every result from both databases rather than from a response.

What it checks:

- **A.** A payment taken at a desk becomes one receipt here, allocated to its bill. A
  resent batch posts nothing twice. A bill paid in the same batch owes nothing. The
  office cannot cancel a bill the desk was paid against.
- **B.** The company profile reaches every desk, with the state as its two-letter code,
  and a later save replaces it.
- **C/D.** HSN codes and billing addresses cross both ways. A desk edit that sends no
  address keeps the one on file.
- **E.** An office invoice is never sent to a desk. An office cancellation reaches the
  desk. A customer saved at both desks under one mobile and merged by the owner stays one
  customer on each desk, on the same row, under the kept name.

CI runs it on every pull request (`.github/workflows/ci.yml`, job `desk-sync`).

## Running it here

With Postgres up and the database set up (`mix ecto.setup`, whose seeds make the owner):

```sh
cargo build --manifest-path test/e2e/desk_sync/desk/Cargo.toml
mix phx.server                       # in another terminal
mix run test/e2e/desk_sync/run.exs
```

It takes about three minutes, mostly the desks' sync cycles, which are spaced to stay well
inside the per-desk rate limit (`E2E_POLL_SECS`, `E2E_SYNC_SECS`). Each run registers two
new desks and uses new mobiles and item codes, so it can be run again on the same
database. It changes the company profile.

`E2E_ENDPOINT` points the desks elsewhere (default
`http://localhost:4000/api/sync/v2`), and `E2E_DESK_BIN` names a desk binary built
somewhere else.
